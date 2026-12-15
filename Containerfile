FROM quay.io/crunchtools/ubi10-httpd

# The base still carries httpd 2.4.63-13.el10_2.8 and mod_http2 2.0.29-5.el10_3.1,
# both hit by CVE-2026-137827 (Critical), which fails the image scan. Pin the
# fixed builds exactly (S1); drop this once ubi10-httpd ships them.
ARG HTTPD_EVR=2.4.63-13.el10_3.9
ARG MOD_HTTP2_EVR=2.0.29-5.el10_3.2
RUN dnf -y upgrade httpd-${HTTPD_EVR} httpd-core-${HTTPD_EVR} \
      httpd-tools-${HTTPD_EVR} httpd-filesystem-${HTTPD_EVR} \
      mod_lua-${HTTPD_EVR} mod_http2-${MOD_HTTP2_EVR} \
 && dnf clean all

# Register with RHSM, install, and unregister in ONE layer (constitution II):
# nothing is committed to a layer, and unregister+clean run on any exit — even
# if the install below fails — so no RHSM consumer leaks as a ghost host.
RUN --mount=type=secret,id=activation_key \
    --mount=type=secret,id=org_id <<'EOF'
set -euo pipefail
if [ -s /run/secrets/activation_key ] && [ -s /run/secrets/org_id ]; then
    subscription-manager register \
        --activationkey="$(cat /run/secrets/activation_key)" \
        --org="$(cat /run/secrets/org_id)"
    trap 'subscription-manager unregister || true; subscription-manager clean || true' EXIT
fi
# EPEL 10 for Nagios packages
dnf install -y https://dl.fedoraproject.org/pub/epel/epel-release-latest-10.noarch.rpm
dnf install -y \
    nagios \
    nagios-plugins-ping \
    nagios-plugins-http \
    nagios-plugins-tcp \
    nagios-plugins-load \
    nagios-plugins-disk \
    nagios-plugins-procs \
    nagios-plugins-swap \
    nagios-plugins-users \
    nagios-plugins-ssh \
    nagios-plugins-nrpe \
    nagios-plugins-by_ssh \
    nagios-plugins-ntp \
    nagios-plugins-dns \
    curl \
    jq \
    mailx
dnf clean all
EOF

# Structural setup — these rarely change
# The packaged sample objects must be readable by nagios, so the image can boot
# Nagios on its own config in the release gate (RT#1550). Production bind-mounts
# its real configs over these, so this changes nothing there.
RUN chgrp -R nagios /etc/nagios/objects && chmod -R g+rX /etc/nagios/objects && \
    chown -R root:nagios /etc/nagios/private && \
    mkdir -p /var/spool/nagios/checkresults /var/spool/nagios/cmd \
             /var/log/nagios/rw /var/log/nagios/spool \
             /etc/nagios/objects/custom /etc/nagios/auth && \
    chown -R nagios:nagios /var/spool/nagios /var/log/nagios && \
    chown root:nagios /etc/nagios/objects/custom && \
    echo "cfg_dir=/etc/nagios/objects/custom" >> /etc/nagios/nagios.cfg && \
    sed -i 's/nagiosadmin/admin/g' /etc/nagios/cgi.cfg && \
    chmod u+s /usr/lib64/nagios/plugins/check_ping && \
    usermod -aG nagios apache && \
    chmod 2770 /var/spool/nagios/cmd && \
    rm -f /etc/httpd/conf.d/welcome.conf

# Oneshot to re-add apache to nagios group on every boot
# (--tmpfs /etc wipes /etc/group from the image layer on each start)
RUN printf '[Unit]\nDescription=Fix Nagios command pipe permissions\nBefore=nagios.service httpd.service\n\n[Service]\nType=oneshot\nExecStart=/bin/bash -c "usermod -aG nagios apache && chmod 2770 /var/spool/nagios/cmd"\n\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/nagios-fix-perms.service

# Enable services
RUN systemctl enable nagios httpd nagios-fix-perms

LABEL maintainer="fatherlinux <scott.mccarty@crunchtools.com>"
LABEL description="Nagios Core monitoring — all configs bind-mounted from host"
LABEL org.opencontainers.image.source=https://github.com/crunchtools/nagios
LABEL org.opencontainers.image.description="Nagios Core on UBI 10 — config, scripts, and credentials are bind-mounted at runtime"
LABEL org.opencontainers.image.licenses=AGPL-3.0-or-later

ENTRYPOINT ["/sbin/init"]

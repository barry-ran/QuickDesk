#!/bin/bash
# Server-side reinstall run detached from the SSH session.
exec > /tmp/qd-install.log 2>&1
dpkg -i /home/dxdw/quickdesk-host/quickdesk-client_1.0.0_amd64.deb
rc=$?
echo "DPKG_EXIT=$rc"
dpkg -l | grep quickdesk
exit $rc

#!/usr/bin/env bash
echo "=== Users ==="
grep "arkova" /etc/passwd
echo "=== Home ==="
ls -la /home/arkova/
echo "=== Trying su ==="
su -l arkova -c "whoami" 2>&1
echo "=== Exit: $? ==="
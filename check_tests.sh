#!/usr/bin/env bash
grep -E "SUCCESS|FAIL|Error|passed|failed|All tests|exit|File" /tmp/test_output.txt
echo "==="
tail -20 /tmp/test_output.txt
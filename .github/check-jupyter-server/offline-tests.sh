#!/bin/bash
# Runs inside the finished scanner image, with no network, from .github/workflows/check-jupyter-server.yaml.
# Writes one log per check and a results table to /out. Exits 1 if any required check fails.
cd /src || exit 1
status=0
echo "| Check | Result |" > /out/results.md
echo "| --- | --- |" >> /out/results.md

# Runs one check, prints its log in a collapsed group of the job log, and records the result.
# With `optional`, a failure is recorded but does not fail the job.
# Each check runs in a subshell, so that its `cd` does not change the directory of the checks after it. The output goes
# to a file, not through a pipe: a process that a check leaves running would keep a pipe open and the check would
# never end.
run_check() {
  local name=$1 kind=$2
  shift 2
  local start=$SECONDS
  if ("$@") > "/out/$name.log" 2>&1 < /dev/null; then
    result=pass
  elif [[ $kind == optional ]]; then
    result="fail (not required)"
  else
    result=FAIL
    status=1
  fi
  echo "::group::$name: $result"
  cat "/out/$name.log"
  echo "::endgroup::"
  echo "| $name | $result ($((SECONDS - start)) s) |" >> /out/results.md
}

# This script is not an interactive shell, so ~/.bashrc is not read: the tools must be on PATH from the image.
tools_on_path() {
  command -v python jupyter pandoc curl && python --version && jupyter server --version && pandoc --version | head -1
}

# The live server command that the threat model gives: a request with the token gets 200, one without it gets 403.
server_auth() {
  (exec jupyter server --allow-root --no-browser --IdentityProvider.token=secret) > /out/server.log 2>&1 < /dev/null &
  local pid=$! with='' without=''
  for _ in $(seq 60); do
    with=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H "Authorization: token secret" \
      http://localhost:8888/api/contents)
    [[ $with == 200 ]] && break
    sleep 1
  done
  without=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://localhost:8888/api/contents)
  echo "with the token: $with"
  echo "without the token: $without"
  kill "$pid"
  wait "$pid"
  cat /out/server.log
  [[ $with == 200 && $without == 403 ]]
}

# The nbconvert handler tests skip themselves without pandoc, so a skipped test fails this check.
nbconvert_tests() {
  timeout -k 10 600 python -m pytest -q -p no:cacheprovider -o log_cli_level=warning tests/nbconvert \
    > /out/nbconvert-pytest.log 2>&1
  local rc=$?
  cat /out/nbconvert-pytest.log
  [[ $rc == 0 ]] && ! grep -q SKIPPED /out/nbconvert-pytest.log
}

# As root, the servers that tests/extension/test_launch.py starts without --allow-root exit, and its token file test
# then leaves JUPYTER_TOKEN_FILE set for the tests after it. The threat model gives the same --ignore.
python_tests() {
  timeout -k 30 1800 python -m pytest -q -p no:cacheprovider --timeout 100 -o log_cli_level=warning \
    --ignore tests/extension/test_launch.py
}

run_check tools-on-path required tools_on_path
run_check server-auth required server_auth
run_check nbconvert-tests required nbconvert_tests
run_check python-tests required python_tests
exit $status

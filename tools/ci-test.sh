#!/bin/zsh
# Unit tests for CI. Swift Testing holds back its output, so a stuck test says nothing: after
# LIMIT seconds (default 300) this prints where every thread is, stops the tests and fails.
# Arguments go to swift build and swift test, e.g. --scratch-path <folder>.
set -u
cd "${0:A:h:h}"
limit=${LIMIT:-300}
swift build --build-tests "$@" || exit 1
swift test --skip-build "$@" &
tests=$!
for (( second = 0; second < limit; second++ )); do
  kill -0 $tests 2>/dev/null || { wait $tests; exit $?; }
  sleep 1
done
children() { local child; for child in $(pgrep -P $1); do echo $child; children $child; done }
running=($(children $tests))
echo "STUCK after $limit s"
report=$(mktemp)
for process in $running; do
  echo "== $(ps -o command= -p $process | cut -c1-120)"
  sample $process 2 -mayDie -file $report >/dev/null 2>&1 && sed -n '/^Call graph/,/^Binary Images/p' $report
done
rm -f $report
kill -9 $running $tests 2>/dev/null
exit 1

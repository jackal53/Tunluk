#!/bin/bash
# Observe an existing process for <seconds> (1 s interval). CPU % is derived from deltas of the
# cumulative CPU time (ps time=, 10 ms resolution), because ps %cpu on macOS is a decayed average.
# Per-interval CPU % is relative to one core. RSS is reported in KiB by macOS ps.
set -euo pipefail
export LC_ALL=C
if [[ $# != 2 || ! $1 =~ ^[1-9][0-9]*$ || ! $2 =~ ^[1-9][0-9]*$ ]]; then
  echo "Usage: $0 <pid> <seconds> (positive integers)" >&2
  exit 2
fi

for ((i = 0; i <= $2; i++)); do
  sample="$(ps -p "$1" -o time=,rss=)" || { echo "process exited at ${i}s: partial result" >&2; break; }
  printf '%s %s %d\n' "$sample" "$(perl -MTime::HiRes=time -e 'printf "%.3f", time')" "$i"
  if ((i < $2)); then sleep 1; fi
done | awk '
  function secs(t,   a, k, v) {   # [[H:]M:]S.cc -> seconds
    k = split(t, a, ":"); v = 0
    for (j = 1; j <= k; j++) v = v * 60 + a[j]
    return v
  }
  NF == 4 {
    c = secs($1); r = $2; w = $3
    if (have) {
      n++
      cpu[n] = (c - pc) / (w - pw) * 100
      sum += cpu[n]; dc += c - pc; dw += w - pw
    }
    have = 1; pc = c; pw = w
    if (!rs) rs = r
    re = r; if (r > peak) peak = r
  }
  END {
    if (!n) { print "No samples collected. Check the process ID." > "/dev/stderr"; exit 1 }
    for (a = 2; a <= n; a++) { v = cpu[a]; for (b = a - 1; b >= 1 && cpu[b] > v; b--) cpu[b + 1] = cpu[b]; cpu[b + 1] = v }
    printf "Samples: %d (1 s intervals)\n", n
    printf "CPU (%% of one core): mean %.2f (total %.3f s CPU / %.1f s wall)  p95 %.2f  max %.2f\n", sum / n, dc, dw, cpu[int((95 * n + 99) / 100)], cpu[n]
    printf "RSS (KiB): start %d  end %d  max %d\n", rs, re, peak
  }'

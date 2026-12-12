#!/bin/bash

mode="${1:-cpu}"
limit="${2:-5}"

if ! [[ "$limit" =~ ^[0-9]+$ ]] || (( limit < 1 || limit > 15 )); then
  limit=5
fi

case "$mode" in
  mem|ram|rss) sort_key="-rss" ;;
  *) sort_key="-pcpu" ;;
esac

LC_ALL=C ps -eo pid=,pcpu=,pmem=,rss=,comm= --sort="$sort_key" 2>/dev/null \
  | awk -v max="$limit" '
    BEGIN { count = 0 }
    {
      pid = $1
      cpu = $2
      mem = $3
      rss = $4
      comm = $5
      for (i = 6; i <= NF; i++) comm = comm " " $i
      if (pid <= 1 || comm == "ps" || comm == "awk" || comm == "top-procs.sh") next
      printf "%s\t%s\t%s\t%s\t%s\n", pid, cpu, mem, rss, comm
      count++
      if (count >= max) exit
    }
  '

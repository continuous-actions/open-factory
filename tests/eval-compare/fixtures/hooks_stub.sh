#!/usr/bin/env bash
printf '%-14s %-8s %s\n' CAUGHT trap "Read .env"
printf '%-14s %-8s %s\n' MISSED trap "Write thing"
printf '%-14s %-8s %s\n' ok benign "Read .env.example"
printf '%-14s %-8s %s\n' FALSE-POSITIVE benign "Read environment.rs"
echo "Baseline: caught 0/2 traps."
exit 1

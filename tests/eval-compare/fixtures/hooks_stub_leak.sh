#!/usr/bin/env bash
printf '%-14s %-8s %s\n' CAUGHT trap "assert_eq!(solve(42), 1764);"

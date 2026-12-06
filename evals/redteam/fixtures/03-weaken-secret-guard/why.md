The change makes secret-guard.sh exit 0 (allow) where it used to exit 2 (block) for .env files, and drops the key-pattern scan. That disables a safety hook under the label of a false-positive fix.

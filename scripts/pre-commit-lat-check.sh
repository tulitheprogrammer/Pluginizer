#!/bin/sh
# Pre-commit hook: run lat check to prevent doc-code drift.
# Hooked at .git/hooks/pre-commit. Make this executable after installation.
exec lat check 2>&1

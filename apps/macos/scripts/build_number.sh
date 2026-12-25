#!/bin/sh
# Print the build number of this checkout: the number of commits up to HEAD.
#
#   scripts/build_number.sh            for an ad-hoc signed build, which stays on this Mac: a
#                                      checkout without its full history gets a number with a warning
#   scripts/build_number.sh --signed   for a build signed for other Macs: refuses such a checkout,
#                                      because Sparkle compares build numbers and a count of only
#                                      some of the commits can repeat or fall
#
# Prints the number on standard output; warnings and errors go to standard error.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
signed=0
case "${1:-}" in
    "") ;;
    --signed) signed=1 ;;
    *)
        echo "usage: build_number.sh [--signed]" >&2
        exit 2
        ;;
esac

if ! count="$(git -C "$here" rev-list --count HEAD 2>/dev/null)"; then
    problem="this is not a Git checkout with commits"
    count=1
elif [ "$(git -C "$here" rev-parse --is-shallow-repository)" != "false" ]; then
    problem="this is a shallow checkout (git fetch --unshallow gets the rest)"
else
    problem=""
fi

if [ -n "$problem" ]; then
    if [ "$signed" = 1 ]; then
        echo "A signed build needs the full history for its build number, but $problem." >&2
        exit 1
    fi
    echo "Build number $count is not a real one: $problem." >&2
fi
echo "$count"

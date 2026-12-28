#!/bin/sh
# SPDX-License-Identifier: MIT-0
# The requests and answers of the Galaxy S9's fingerprint application (drivers/soc/exynos/hakios.exynos_tee_bio.h) checked on this
# machine: tools/exynos_tee_bio_test.c built against it under the address and undefined-behaviour sanitizers, and run.
# usage: tools/exynos-tee-bio-test.sh
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cc -O1 -g -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all tools/exynos_tee_bio_test.c \
    -o "$tmp/exynos_tee_bio_test"
"$tmp/exynos_tee_bio_test"

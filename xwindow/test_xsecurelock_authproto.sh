#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
UNDER_TEST="$ROOT/xwindow/bin/xsecurelock-authproto"
TEST_DIR=$(mktemp -d /tmp/xsecurelock-authproto-test.XXXXXX)
trap 'rm -rf "$TEST_DIR"' EXIT

EVENT_LOG="$TEST_DIR/events"
BG_LOCK="$TEST_DIR/bg.lock"

# Write noise to stdout. It must not reach the password pipe.
cat >"$TEST_DIR/brightnessctl" <<'EOF'
#!/usr/bin/env bash
printf 'brightnessctl:%s\n' "$*" >> "$TEST_EVENTS"
if [[ " $* " == *" -m "* ]]; then
	[[ $FAKE_CURRENT == fail ]] && exit 1
	printf 'intel_backlight,backlight,%s,0%%,400\n' "$FAKE_CURRENT"
fi
printf 'brightnessctl-noise\n'
EOF

cat >"$TEST_DIR/authproto" <<'EOF'
#!/usr/bin/env bash
printf 'authproto-start\n'
cat
EOF
chmod +x "$TEST_DIR/brightnessctl" "$TEST_DIR/authproto"

# The detached brightness job inherits fd 8. The lock stays held until that job exits.
run_case() {
	: >"$EVENT_LOG"
	{
		flock 8
		printf 'secret\n' |
			FAKE_CURRENT=$1 \
				TEST_EVENTS="$EVENT_LOG" \
				XSECURELOCK_RUN_REAL_AUTHPROTO="$TEST_DIR/authproto" \
				XSECURELOCK_RUN_BRIGHTNESSCTL="$TEST_DIR/brightnessctl" \
				"$UNDER_TEST" >"$TEST_DIR/out"
	} 8>"$BG_LOCK"
	flock -w 5 "$BG_LOCK" true
	[[ $(<"$TEST_DIR/out") == $'authproto-start\nsecret' ]]
	rg -q '^brightnessctl:-c backlight -m$' "$EVENT_LOG"
}

# 10 of 400 is 2.5%.
run_case 10
rg -q '^brightnessctl:-q -c backlight set 5%$' "$EVENT_LOG"

# 20 of 400 is exactly 5%.
run_case 20
if rg -q ' set ' "$EVENT_LOG"; then
	printf 'brightness at the minimum was changed\n' >&2
	exit 1
fi

run_case 200
if rg -q ' set ' "$EVENT_LOG"; then
	printf 'bright screen was dimmed\n' >&2
	exit 1
fi

# A brightness failure must not stop authentication.
run_case fail
if rg -q ' set ' "$EVENT_LOG"; then
	printf 'failed query changed the brightness\n' >&2
	exit 1
fi

printf 'xsecurelock authproto wrapper tests passed\n'

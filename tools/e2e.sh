#!/usr/bin/env bash
# In-game check for Im-Fast: the server's movement checks start off.
#
# Im-Fast raises five thresholds of NeoForge's movement validation so a guest is
# never sent back. Horizon reads two of them from the game rules
# `player_movement_check` and `elytra_movement_check`; this port puts both off
# on the first running server tick of an open world. The checks only run for a
# guest (`shouldCheckPlayerMovement` exempts the single-player owner), so the run
# is a LAN host and a LAN guest.
#
# Leg A (the modded game, a real guest):
#   1. the rules read false on the host at world start (asserted);
#   2. the blind-wall probe with the rules off (asserted): the guest's client
#      does NOT know the wall (it keeps only WALL_BLIND_CHUNKS of chunks), the
#      server does, and its collision replay stops the huge stride the boosted
#      guest sends -- the "moved wrongly" refusal -- and sends the guest back.
#      With the port's `player_move_check` hook the same move is let stand.
#   3. the fast guest walks with the rules off and keeps the ground it gains
#      (asserted; SELFTEST=1 inverts it and must fail);
#   4. measured, printed: the same walk with the rules back on.
# Leg B (the unmodified game, control): both rules read true at world start,
#   and the same blind-wall probe is refused by the unmodified server.
#
# Transport (7ec3f5b): a guest may no longer `tp` itself ("tp requires the
# world's host", control.rs:540), and a server teleport bypasses the movement
# check, so the old 200-block position write cannot drive the differential any
# more. The walk uses the Speed effect; the wall probe adds a movement-speed
# modifier so one tick crosses the blind distance before a chunk can arrive.
#
# GAME must name a game the launcher built with the mod (a flat .hmod is
# compiled into the game): the hosted pipeline builds it; locally
#   horizon-launcher native-build ports/imfast --instance <instance> --trust-native-code
# and then `GAME=<that horizon-client> tools/e2e.sh`.
set -euo pipefail
trap 'echo "FAILED at line $LINENO: $BASH_COMMAND" >&2' ERR

CLONE=${CLONE:-/home/adlf/Desktop/all_the_mods_10_rust_rewrite}
PORT=${PORT:-$CLONE/ports/imfast}
SHARED=${SHARED:-$CLONE/ports/_shared/bin/horizon-7ec3f5b}
CTL=${CTL:-$SHARED/horizon-ctl}
GAME=${GAME:-$PORT/target/horizon-cargo/fast/horizon-client}
CONTROL_GAME=${CONTROL_GAME:-$SHARED/horizon-client}
RES=${RES:-${HORIZON_RES:-/home/adlf/Desktop/horizon/.local/horizon-client/26.3}}
SOCK=${SOCK:-/tmp/opencode/imfast-e2e.sock}
GSOCK=${GSOCK:-/tmp/opencode/imfast-e2e-guest.sock}
SELFTEST=${SELFTEST:-0}
# The effect level that makes one walking tick exceed the server's 100-block
# squared limit; 255 is the command's maximum.
SPEED=255
WALK=0.3          # seconds of walking for the measured legs
KEEP=25           # blocks the fast guest must gain with the checks off
REFUSE=25         # blocks a refused walk may drift

for f in "$CTL" "$GAME" "$CONTROL_GAME"; do
    [ -x "$f" ] || { echo "missing binary: $f" >&2; exit 1; }
done
[ -d "$RES/assets" ] || { echo "missing prepared resources: $RES" >&2; exit 1; }

SCRATCH=$(mktemp -d "${E2E_TMP:-/tmp/opencode}"/imfast-home.XXXXXX)
export HORIZON_LAUNCHER_HOME=$SCRATCH/launcher
export XDG_DATA_HOME=$SCRATCH/data
export XDG_CONFIG_HOME=$SCRATCH/config
export HORIZON_NO_AUDIO=1
mkdir -p "$(dirname "$SOCK")" "$(dirname "$GSOCK")"
rm -f "$SOCK" "$GSOCK"
cd "$SCRATCH"

ctl() { "$CTL" --socket "$SOCK" "$@"; }
gctl() { "$CTL" --socket "$GSOCK" "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
say() { echo "== $* =="; }

# The value a game rule has, read through the vanilla command on the console.
# `messages` replies newest first, so the first matching line is the answer to
# this query rather than an earlier one.
rule() { # game-caller rule-id
    local game=$1 id=$2
    "$game" command "gamerule $id" >/dev/null
    "$game" wait 2 >/dev/null
    "$game" messages 10 | jq -r '.chat[]' 2>/dev/null \
        | sed -n "s/^Game rule $id is currently set to \(.*\)$/\1/p" | head -1
}
pos() { "$1" state | jq -r ".player.position[$2]"; }
near() { # value target tolerance
    awk -v a="$1" -v b="$2" -v t="$3" 'BEGIN { d = a - b; if (d < 0) d = -d; exit !(d < t) }'
}
lt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a < b) }'; }
gt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a > b) }'; }
# The game writes its log beside its control socket (`horizon-ctl launch`
# replies with that path); `horizon-ctl logs` looks under XDG_DATA_HOME and
# finds nothing in this harness, so every earlier count of a server line here
# was a false zero. Read the file the game actually writes.
HOSTLOG_FILE=${HOSTLOG_FILE:-${SOCK%.sock}.log}
GUESTLOG_FILE=${GUESTLOG_FILE:-${GSOCK%.sock}.log}
warns() { grep -c "$1" "$HOSTLOG_FILE" 2>/dev/null || true; }
# The host's own record of the guest's position: what the server accepted, not
# what the client predicted (at high speed the client runs far ahead of it).
server_x() { ctl lan status | jq -r '.guests[] | select(.name=="Guest") | .position[0]' | head -1; }

# Every run ends with its status line, so the artefact proves the verdict.
finish() {
    local status=$?
    gctl quit >/dev/null 2>&1 || true
    ctl quit >/dev/null 2>&1 || true
    sleep 1
    rm -rf "$SCRATCH" || true
    echo "E2E EXIT:$status"
}
trap finish EXIT

# The launch reply names the running game's log (a per-launch hashed path);
# the stub beside the socket only holds the startup. Keep it for `warns`.
LAUNCH_REPLY=""
launch() { # socket home binary
    local socket=$1 home=$2 binary=$3
    LAUNCH_REPLY=$(HORIZON_HOME=$home "$CTL" --socket "$socket" launch \
        --game "$binary" --headless --resources "$RES" --no-pause)
    printf '%s\n' "$LAUNCH_REPLY"
}
launched_log() { printf '%s\n' "$LAUNCH_REPLY" | jq -r '.log // empty'; }

say "leg A: a LAN host with the mod, and a guest"
launch "$SOCK" "$SCRATCH/host" "$GAME"
HOSTLOG_FILE=$(launched_log)
ctl open ImFastHost 20261109 creative >/dev/null
ctl wait-ready 400
ctl command "gamerule spawn_mobs false" >/dev/null
ctl command "defaultgamemode creative" >/dev/null
PORT_NUMBER=$(ctl lan open 0 commands | jq -r '.port')
echo "LAN port: $PORT_NUMBER"
[ "$PORT_NUMBER" != "null" ] || fail "the host did not open its world to LAN"

launch "$GSOCK" "$SCRATCH/guest" "$GAME"
GUESTLOG_FILE=$(launched_log)
gctl connect "127.0.0.1:$PORT_NUMBER" Guest >/dev/null
gctl wait-for loaded --timeout 300 >/dev/null
gctl wait 40 >/dev/null

ROWS=$(ctl lan status | jq -r '.guests | length')
echo "guests on the host: $ROWS"
[ "$ROWS" -ge 1 ] || fail "the guest never joined the host's world"
GUEST_CREATIVE=$(gctl status | jq -r '.creative')
echo "guest creative: $GUEST_CREATIVE"
[ "$GUEST_CREATIVE" = true ] || fail "the guest is not creative"

# A long flat runway at the guest's own height, so its walk is not stopped by
# terrain. Built from the guest's position, inside the chunks it keeps loaded
# (view distance 10 chunks = 160 blocks), and extended as it advances.
runway() {
    local x y z
    x=$(pos gctl 0 | cut -d. -f1)
    y=$(pos gctl 1 | cut -d. -f1)
    z=$(pos gctl 2 | cut -d. -f1)
    ctl command "fill $((x-10)) $((y-1)) $((z-8)) $((x+120)) $((y-1)) $((z+8)) minecraft:stone" >/dev/null
    ctl command "fill $((x-10)) $y $((z-8)) $((x+120)) $((y+3)) $((z+8)) minecraft:air" >/dev/null
    ctl wait 2 >/dev/null
}
runway
gctl look 270 0 >/dev/null   # face east (+x)

say "the mod puts both movement checks off, at world start"
PLAYER_RULE=$(rule ctl player_movement_check)
ELYTRA_RULE=$(rule ctl elytra_movement_check)
echo "player_movement_check=$PLAYER_RULE elytra_movement_check=$ELYTRA_RULE"
[ "$PLAYER_RULE" = false ] || fail "player_movement_check is '$PLAYER_RULE', expected false"
[ "$ELYTRA_RULE" = false ] || fail "elytra_movement_check is '$ELYTRA_RULE', expected false"

# --- the blind-wall probe: the server's "moved wrongly" refusal --------------
# The server refuses (and sends back) a move only when its collision replay
# stops short of the client's claim ("moved wrongly"). So the guest's client
# must NOT know the wall when it sends the move: a client keeps only its render
# distance of chunks, so it is shrunk to WALL_BLIND_CHUNKS and the wall is put
# WALL_AHEAD blocks ahead -- out of the guest's view, inside the server's (the
# server loads for its own view distance, not the guest's requested one). A
# movement-speed modifier makes the boosted guest cross the blind distance in
# about one tick, far inside a chunk send, so the wall cannot arrive first.
WALL_BLIND_CHUNKS=2
WALL_AHEAD=80
WALL_SPEED=1000   # add_multiplied_total on movement_speed: 0.1 -> 100.1

# Does the hub take a guest's ordinary move at all? The wall probe's conclusion
# depends on it: an ignored move and a refused one both keep the server's
# position, and only a taken one moves it.
slow_walk() {
    local sx0 sx1 cx0 cx1
    runway
    gctl look 270 0 >/dev/null
    sx0=$(server_x); cx0=$(pos gctl 0)
    gctl key w down >/dev/null
    sleep 1
    gctl key w up >/dev/null
    gctl wait 5 >/dev/null
    sx1=$(server_x); cx1=$(pos gctl 0)
    echo "SLOW walk server x: $sx0 -> $sx1 client x: $cx0 -> $cx1"
    gt "$sx1" "$sx0" \
        || fail "the server did not take the guest's slow walk (server x $sx0 -> $sx1): no move of this guest reaches the hub"
}

wall_probe() { # label expect(refused|kept)
    local label=$1 expect=$2 before_x before_y before_z wall y z
    local at_fill host_view guest_view after lines moved pmc sx0 sx1 section from_line
    local ground_x ground_y ground_z px pz
    runway
    gctl look 270 0 >/dev/null
    ground_x=$(pos gctl 0); ground_y=$(pos gctl 1); ground_z=$(pos gctl 2)
    px=$(printf '%.0f' "$ground_x"); pz=$(printf '%.0f' "$ground_z")
    # A flat platform high in the air: once the guest is past the wall it slides
    # off into open air, so no later collision can be counted as this walk's.
    ctl command "fill $((px-10)) 199 $((pz-8)) $((px+180)) 199 $((pz+8)) minecraft:stone" >/dev/null
    ctl command "fill $((px-10)) 200 $((pz-8)) $((px+180)) 203 $((pz+8)) minecraft:air" >/dev/null
    ctl command "tp Guest $px 200 $pz" >/dev/null
    ctl wait 10 >/dev/null
    echo "GAMEMODE[$label]: $(ctl command "gamemode survival Guest" 2>&1 || true)"
    echo "ATTRIBUTE[$label]: $(ctl command "attribute Guest minecraft:movement_speed modifier add imfast:probe $WALL_SPEED add_multiplied_total" 2>&1 || true)"
    gctl render-distance "$WALL_BLIND_CHUNKS" >/dev/null
    ctl wait 10 >/dev/null
    before_x=$(pos gctl 0)
    before_y=$(pos gctl 1)
    before_z=$(pos gctl 2)
    sx0=$(server_x)
    y=$(printf '%.0f' "$before_y")
    z=$(printf '%.0f' "$before_z")
    wall=$(awk -v x="$before_x" -v a="$WALL_AHEAD" 'BEGIN { printf "%d", x + a }')
    ctl command "fill $wall $y $((z-2)) $((wall+8)) $((y+2)) $((z+2)) minecraft:stone" >/dev/null
    ctl wait 1 >/dev/null
    at_fill=$(pos gctl 0)
    host_view=$(ctl block "$wall" "$y" "$z" | jq -r '.block' 2>/dev/null)
    guest_view=$(gctl block "$wall" "$y" "$z" | jq -r '"\(.block) loaded=\(.loaded)"' 2>/dev/null)
    echo "CLIENT[$label] before: $(gctl status | jq -c '{screen, creative, render_distance, chunks, player: .player.position}')"
    # The host's own lines are attributed to this walk by the log's position
    # at its start (the markers are not logged by this logger): a plain
    # before/after count would also catch the guest's slide after the keys are
    # released, and the game flushes the log on the server thread, not when we
    # count it.
    from_line=$(wc -l < "$HOSTLOG_FILE" 2>/dev/null || echo 0)
    gctl key w down >/dev/null
    sleep 0.15
    gctl key w up >/dev/null
    after=$(pos gctl 0)
    sx1=$(server_x)
    ctl command "tp Guest $ground_x $ground_y $ground_z" >/dev/null
    ctl wait 10 >/dev/null
    section=$(tail -n "+$((from_line+1))" "$HOSTLOG_FILE" 2>/dev/null || true)
    lines=$(printf '%s\n' "$section" | grep -c "moved wrongly" || true)
    moved=$(printf '%s\n' "$section" | grep -c "moved too quickly" || true)
    pmc=$(rule ctl player_movement_check)
    echo "WALL[$label] player_movement_check=$pmc guest x client before: $before_x at fill: $at_fill after: $after; server before: $sx0 after: $sx1 wall x: $wall; wall at fill: host=$host_view guest=$guest_view; host lines in the walk: moved wrongly $lines, moved too quickly $moved"
    echo "WINDOW[$label]: $(printf '%s\n' "$section" | grep -c . || true) line(s); the movement ones:"; printf '%s\n' "$section" | grep "moved" || true
    [ "$host_view" = minecraft:stone ] \
        || fail "WALL[$label]: the server has no wall to stop the move (host reads '$host_view')"
    case "$guest_view" in
        minecraft:stone*) fail "WALL[$label]: the guest's client already knows the wall ($guest_view), so its own collision, not the server, decides" ;;
    esac
    case "$sx1" in ''|null) fail "WALL[$label]: the host has no record of the guest after the walk" ;; esac
    case "$expect" in
        refused)
            lt "$sx1" "$wall" \
                || fail "WALL[$label]: the server's guest is past the wall (server x $sx1, wall $wall): the move was not stopped"
            [ "$lines" -ge 1 ] || fail "WALL[$label]: no 'moved wrongly' line was logged"
            ;;
        kept)
            gt "$sx1" "$wall" \
                || fail "WALL[$label]: the server's guest did not get past the wall (server x $sx1, wall $wall)"
            [ "$lines" -eq 0 ] || fail "WALL[$label]: $lines 'moved wrongly' line(s) logged although the check was allowed"
            ;;
        *) fail "WALL[$label]: unknown expectation '$expect'" ;;
    esac
    ctl command "fill $wall $y $((z-2)) $((wall+8)) $((y+2)) $((z+2)) minecraft:air" >/dev/null
    ctl command "attribute Guest minecraft:movement_speed modifier remove imfast:probe" >/dev/null
    ctl command "gamemode creative Guest" >/dev/null
    gctl render-distance "${GUEST_RD:-12}" >/dev/null
    ctl wait 5 >/dev/null
}

GUEST_RD=$(gctl status | jq -r '.render_distance')
if [ "$SELFTEST" = 0 ]; then
    say "a slow walk: the server takes the guest's own move"
    slow_walk
    # The port's player_move_check lets the moved-wrongly refusal stand: the
    # guest's blind stride through the wall is committed.
    wall_probe "rules-off" kept
fi

ctl command "effect give @a speed 99999 $SPEED true" >/dev/null
ctl wait 4 >/dev/null

say "the guest walks at Speed $SPEED; with the checks off nothing sends it back"
BEFORE=$(pos gctl 0)
gctl key w down >/dev/null
sleep "$WALK"
gctl key w up >/dev/null
gctl wait 10 >/dev/null
AFTER=$(pos gctl 0)
echo "guest x before: $BEFORE after: $AFTER (gained $(awk -v a="$AFTER" -v b="$BEFORE" 'BEGIN{printf "%.2f", a-b}'))"
GAINED=$(awk -v a="$AFTER" -v b="$BEFORE" -v k="$KEEP" 'BEGIN{print (a-b > k) ? 1 : 0}')
[ "$GAINED" = 1 ] || fail "the guest was sent back: x=$AFTER, expected more than $((BEFORE+KEEP))"

if [ "$SELFTEST" = 1 ]; then
    say "selftest: expect the guest to have been sent back (must fail)"
    # The marker "(selftest, must fail)" is the workflow's contract for an
    # inverted leg: it accepts a non-zero exit only when the log carries it.
    near "$AFTER" "$BEFORE" "$REFUSE" \
        || fail "SELFTEST: the guest was not sent back, so the assertion is alive (selftest, must fail)"
    echo "SELFTEST unexpectedly saw the guest sent back"
    exit 0
fi

# --- Measurements for the next assertion (printed) ---------------------------
runway

say "measure a: the same walk with the checks on, after a pause"
ctl command "gamerule player_movement_check true" >/dev/null
ctl command "gamerule elytra_movement_check true" >/dev/null
ctl wait 40 >/dev/null
TQ0=$(warns "moved too quickly")
BEFORE=$(pos gctl 0)
gctl key w down >/dev/null
sleep "$WALK"
gctl key w up >/dev/null
gctl wait 10 >/dev/null
AFTER=$(pos gctl 0)
TQ1=$(warns "moved too quickly")
echo "RULES_ON gained $(awk -v a="$AFTER" -v b="$BEFORE" 'BEGIN{printf "%.2f", a-b}') blocks; host \"moved too quickly\" lines: $((TQ1-TQ0))"

say "leg B: the unmodified game starts with both checks on, and refuses the same wall"
gctl quit >/dev/null 2>&1 || true
ctl quit >/dev/null 2>&1 || true
sleep 2
launch "$SOCK" "$SCRATCH/control" "$CONTROL_GAME"
HOSTLOG_FILE=$(launched_log)
ctl open ImFastControl 20261109 creative >/dev/null
ctl wait-ready 400 >/dev/null
ctl command "gamerule spawn_mobs false" >/dev/null
ctl command "defaultgamemode creative" >/dev/null
PLAYER_RULE=$(rule ctl player_movement_check)
ELYTRA_RULE=$(rule ctl elytra_movement_check)
echo "player_movement_check=$PLAYER_RULE elytra_movement_check=$ELYTRA_RULE (no mod)"
[ "$PLAYER_RULE" = true ] || fail "the game without the mod reads player_movement_check='$PLAYER_RULE'"
[ "$ELYTRA_RULE" = true ] || fail "the game without the mod reads elytra_movement_check='$ELYTRA_RULE'"
# The port is the only difference: the same rules an operator would set, and
# the same blind-wall probe, on a host with no mod at all.
ctl command "gamerule player_movement_check false" >/dev/null
ctl command "gamerule elytra_movement_check false" >/dev/null
PORT_NUMBER=$(ctl lan open 0 commands | jq -r '.port')
[ "$PORT_NUMBER" != "null" ] || fail "the control host did not open its world to LAN"
launch "$GSOCK" "$SCRATCH/control-guest" "$CONTROL_GAME"
GUESTLOG_FILE=$(launched_log)
gctl connect "127.0.0.1:$PORT_NUMBER" Guest >/dev/null
gctl wait-for loaded --timeout 300 >/dev/null
gctl wait 40 >/dev/null
GUEST_RD=$(gctl status | jq -r '.render_distance')
slow_walk
# Without the port's hook the same blind stride is refused (moved wrongly) and
# the guest is sent back: the port is the only difference between the hosts.
wall_probe "control" refused

echo "PASS: the mod puts player_movement_check and elytra_movement_check off at world start and a fast guest's walk is kept with them off; the blind-wall move is let stand by the port's player_move_check hook (moved wrongly allowed) while the unmodified host refuses it (moved wrongly, guest sent back), with the guest's client unaware of the wall in both; the unmodified game starts with both rules on"

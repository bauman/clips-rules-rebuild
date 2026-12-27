#!/bin/sh
# Request a throwaway spot instance to build and test clips-rules-rebuild on,
# wait for it, and print the provision command to run against it.
#
# PORTED from idzip-c/examples/spot.sh on 2026-12-22. That is where fixes to the
# EC2/pricing/AZ logic have been hammered out, so prefer porting a fix back and
# forth over diverging. What changed for this repo: the env-var prefix is
# CLIPS_SPOT_*, the default name is clips-build, and the default type is a
# general-purpose compute box instead of an instance-store one -- see below.
#
#   ./spot.sh                          # default type, waits, prints next steps
#   ./spot.sh --type c7g.2xlarge       # 8 vCPU, 16 GiB -- full version matrix
#   ./spot.sh --type c7g.large         # 2 vCPU,  4 GiB -- one version pair
#   ./spot.sh --list                   # spot instances that are running
#   ./spot.sh --list --all             # ...including on-demand
#   ./spot.sh --terminate i-0123...    # stop paying for one (SPOT ONLY)
#   ./spot.sh --connect                # ssh to the only running spot instance
#   ./spot.sh --connect i-0123...      # ...or a named one
#   ./spot.sh --connect i-0123... nproc           # ...or run one command
#
# Picking one interactively when several are running:
#
#   ./spot.sh --list --tsv | awk '{print $2}' | xargs -o -I@ ./spot.sh --connect @
#
# ⚠ The -o matters and is not optional. xargs gives a child the PIPE as stdin, so
# ssh has no terminal: it warns "Pseudo-terminal will not be allocated", then
# reads an already-exhausted stdin and the shell exits instantly. -o reopens
# /dev/tty for the child, which is the only part that makes an interactive
# session possible. ssh -tt does NOT fix it -- forcing a PTY still leaves stdin
# as the spent pipe. [confirmed by Dan, 2026-08-28]
#   ./spot.sh --dry-run                # check the request without launching
#   ./spot.sh --min-discount 75        # only launch if spot is >=75% off on-demand
#   ./spot.sh --max-price 0.03         # only launch if spot is at or under $/hr
#   ./spot.sh --price                  # just show what it costs right now
#   ./spot.sh --list --tsv             # tab-separated, no decoration, for awk
#
# ⚠ THIS SPENDS MONEY. It launches a real instance, and a spot instance keeps
# billing until it is terminated or reclaimed. --list and --terminate are here so
# that is one command rather than a console visit.
#
# ⚠ It also does NOT set a max price, so the request pays up to the on-demand
# rate. That is the sane default for a short-lived build box -- a low bid mostly
# buys you an instance that never launches, or one reclaimed mid-run -- but it is
# a deliberate choice rather than an oversight.
#
# The AMI, key and security group defaults are read from an instance that already
# works rather than typed from memory. Override any of them.
#
# ⚠ THE DEFAULT AMI IS arm64 (AL2023). An arm64 AMI with an x86_64 --type, or the
# reverse, fails the request with a flat InvalidParameterValue and no hint about
# which half is wrong. To test the x86_64 leg, resolve the matching AMI first:
#
#   aws ssm get-parameter --name \
#     /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
#     --query Parameter.Value --output text
#
# ⚠ AL2023 IS NOT WHAT CI RUNS. CI legs are ubuntu-24.04 / -24.04-arm / -26.04
# (apt, gcc 13/14) plus Windows and macOS. A spot host is dnf and a different gcc,
# so it is a fast *corroborating* check -- "does this build and import on a real
# Linux box of this arch" -- not a substitute for the matrix. Anything that turns
# on the distro's compiler version or on apt package naming will not show up here.
{   # parsed-before-run guard -- DO NOT REMOVE.
    #
    # ⚠ sh/bash read a script INCREMENTALLY, executing each command as it is
    # parsed. Editing this file while an invocation is running therefore shifts
    # the byte offsets under that process, and it resumes mid-token: the symptom
    # is "syntax error near unexpected token" pointing at a line that is valid on
    # disk. Hit for real on 2026-09-02 -- a 42-minute data pull was running while
    # the file was edited, and it died at the very last stage.
    #
    # A brace group forces the whole body to be parsed before anything executes,
    # so a concurrent edit is harmless. The closing brace is the last line.
set -eu

TYPE=${CLIPS_SPOT_TYPE:-c7g.xlarge}       # 4 vCPU, 8 GiB, arm64 -- see the note below
AMI=${CLIPS_SPOT_AMI:-ami-0cded71ff6ab7f608}      # al2023 arm64, kernel 6.18
KEY=${CLIPS_SPOT_KEY:-lion}
SG=${CLIPS_SPOT_SG:-sg-13b79d75}
# Instance profile, attached AT LAUNCH rather than afterwards (in idzip-c this
# carried S3 credentials, and attaching it after the fact was the step that kept
# getting forgotten). **Default EMPTY here: nothing in this repo reads from AWS
# on the host** -- provision.sh rsyncs the tree over ssh and builds it. Pass
# --iam-profile NAME if you add something that needs credentials; an empty value
# simply omits the profile from the launch spec.
IAM_PROFILE=${CLIPS_SPOT_IAM:-}
# --compliant-wipe: overwrite /data before terminating, and write down that we
# did. See the wipe_data() comment for what this does and does not buy.
WIPE=0
WIPE_PASSES=1
WIPE_LOG=""
SUBNET=${CLIPS_SPOT_SUBNET:-}                      # empty => derived from the SG's VPC
NAME=${CLIPS_SPOT_NAME:-clips-build}
SSH_USER=${CLIPS_SPOT_USER:-ec2-user}   # AL2023; other AMIs differ
ROOT_GB=${CLIPS_SPOT_ROOT_GB:-40}
# Cloud-init / EC2Launch script handed to the instance at boot. Needed for Windows,
# where there is no ssh at all until something installs OpenSSH Server -- and the
# security group only opens 22, not 3389, so userdata is the ONLY way in.
USER_DATA=${CLIPS_SPOT_USER_DATA:-}
# ⚠ Spot pricing is PER PRODUCT. A Windows instance costs roughly 3x the Linux rate
# for the same type (licensing), so quoting "Linux/UNIX" for a Windows host
# understates it badly -- and --min-discount / --max-price would then compare a real
# Windows price against a Linux threshold. Must match --ami.
PRODUCT=${CLIPS_SPOT_PRODUCT:-Linux/UNIX}
WAIT=1
DRY=0
PLAN=0
MIN_DISCOUNT=
MAX_PRICE=
PRICE_ONLY=0
TSV=0

usage() {
    cat >&2 <<EOF
usage: $0 [--type T] [--ami A] [--key K] [--sg SG] [--subnet S]
          [--iam-profile NAME | --no-iam] [--user-data FILE]
          [--windows | --product DESC]
          [--root-gb N] [--name N] [--no-wait]
       $0 --list [--tsv] [--all]
       $0 --terminate <instance-id> [--compliant-wipe] [--wipe-passes N]
                                    [--wipe-log FILE]
       $0 --connect <instance-id> [command...]

  --type       instance type (default $TYPE)
  --root-gb    root EBS size (default $ROOT_GB). ⚠ For THIS repo the root volume
               is the only disk that matters: tools/provision.sh builds in
               ~/clips-rules-rebuild and never touches an instance store. 40 GB
               holds the tree plus a dozen cmake-build-* dirs with room over.
  --user-data  boot script (cloud-init on Linux, EC2Launch on Windows). On Windows
               this is the ONLY way in: the SG opens 22, not 3389, so the script has
               to install OpenSSH Server and drop in an authorized key.
  --windows    Windows spot PRICING (~3x Linux for the same type -- licensing) and
               Administrator as the ssh user. Still pass --ami and --user-data.
  --product    spot price product description (default $PRODUCT). Must match --ami,
               or every price shown is for the wrong operating system.
               ⚠ Only the SPOT side is product-aware. The on-demand figure (and so
               the "N% off" column and --min-discount) still comes from the Linux
               price list, so for --windows it is wrong and can read NEGATIVE --
               Windows spot legitimately exceeds Linux on-demand. Use --max-price,
               not --min-discount, for anything but Linux.
  --no-wait    return as soon as the request is placed
  --dry-run    ask EC2 to validate the request and launch nothing
  --plan       print the zone-by-zone decision -- which zones would be tried,
               in what order, and which are skipped for failing a threshold
  --min-discount N  refuse to launch unless spot is N% or more below on-demand
                    (needs pricing:GetProducts; see the note in the script)
  --max-price P     refuse to launch above P dollars/hour -- no extra IAM needed
  --price           report current spot price per AZ and exit
  --tsv             emit tab-separated columns, no header or borders:
                      --list   1 type  2 id  3 ip  4 lifecycle  5 name  6 launched
                               7 $/hr  8 spent-so-far
                             (7 and 8 are APPENDED, so existing $1..$6 hold)

  --list also prints the CURRENT spot price for each instance's type AND zone,
  and uptime x that rate as "SPENT~". Caveats worth knowing:
    * it is an ESTIMATE, not a bill -- the spot price moves while an instance
      runs, and this multiplies the whole uptime by the rate as of now.
    * zone matters as much as type: i8g.2xlarge has run $0.2025 in us-east-1d
      and $0.2283 in us-east-1a on the same day.
    * on-demand rows (--all) show "n/a" rather than a spot price. Quoting them
      a spot rate would understate their cost roughly 3x.
                      --price  1 az    2 price
                    Column order is fixed; scripts may rely on it.
EOF
    exit 2
}
# ---------------------------------------------------------------------------
# attest_sanitization <instance-id> <ip> <wiped> -- state what will actually
# happen to the data on this host, having CHECKED rather than assumed.
#
# AWS destroys instance-store data by discarding the host-held encryption key at
# termination: cryptographic erase, which NIST SP 800-88 Rev. 1 accepts as
# PURGE. That is worth recording -- but ONLY for data that is really on an
# instance store.
#
# ⚠ The claim is false in two situations, and both are easy to end up in:
#   * /data mounted on an EBS volume. EBS with DeleteOnTermination=true is
#     DELETED, which is a different control -- no host-held key is destroyed,
#     and a delete is not a Purge.
#   * any volume with DeleteOnTermination=false, which SURVIVES the terminate
#     entirely. Nothing in this script touches it.
#
# So the backing devices are checked by MODEL and the volume flags via the API,
# and the claim is downgraded or refused rather than printed as a comfortable
# lie. A compliance artefact that overclaims is worse than none. **[2026-09-02]**
# The probe attest_sanitization runs on the host. Selects by MODEL, never by
# device number -- the same rule the disk stage uses, and for the same reason.
PROBE_DATA_BACKING='
if ! mountpoint -q /data 2>/dev/null; then echo notmounted; exit 0; fi
SRC=$(findmnt -no SOURCE /data)
case "$SRC" in
  # ⚠ /sys, NOT "mdadm --detail". mdadm prints each member by the name it was
  # added under, so an EBS volume attached as /dev/sdf appears as /dev/sdf --
  # and a filter matching /dev/nvme silently DROPPED it, leaving only the
  # instance-store member and turning a correct refusal into a FALSE PURGE
  # claim. Verified by building exactly that array. /sys/block/<md>/slaves
  # lists kernel names, always, and needs no parsing. **[2026-09-02]**
  /dev/md*) MEMBERS=$(for s in /sys/block/$(basename "$SRC")/slaves/*; do
                          [ -e "$s" ] && echo "/dev/$(basename "$s")"
                      done) ;;
  *)        MEMBERS=$SRC ;;
esac
# An md device whose members cannot be enumerated must NOT fall through to
# the model check -- /dev/md0 has no MODEL, so it would read as "mixed" and
# REFUSE the claim on a perfectly good RAID0, which is the configuration
# provision.sh creates by default. Say unverified instead.
case "$SRC" in
  /dev/md*) [ -n "$MEMBERS" ] || { echo "unverified cannot enumerate $SRC"; exit 0; } ;;
  *)        [ -n "$MEMBERS" ] || MEMBERS=$SRC ;;
esac
ALL=store
for m in $MEMBERS; do
    case "$(lsblk -dno MODEL "$m" 2>/dev/null)" in
        *"Instance Storage"*) ;;
        *) ALL=mixed ;;
    esac
done
M=$(echo $MEMBERS | tr "\n" " " | sed "s/  *$//")
if [ "$M" = "$SRC" ]; then echo "$ALL $SRC"; else echo "$ALL $SRC <- $M"; fi
'

attest_sanitization() {
    _aid=$1
    _aip=$2
    _awiped=$3

    printf '\n  === sanitization (NIST SP 800-88 Rev. 1)\n'
    printf '    instance:   %s\n' "$_aid"
    printf '    at:         %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    _ebs=$(aws ec2 describe-instances --instance-ids "$_aid" \
             --query 'Reservations[0].Instances[0].BlockDeviceMappings[].[Ebs.VolumeId,DeviceName,Ebs.DeleteOnTermination]' \
             --output text 2>/dev/null)
    _survivors=0
    if [ -n "$_ebs" ]; then
        _survivors=$(printf '%s\n' "$_ebs" | awk '$3=="False"' | wc -l | tr -d ' ')
        printf '%s\n' "$_ebs" | while read -r _vol _dev _dot; do
            [ -n "$_vol" ] || continue
            if [ "$_dot" = "True" ]; then
                printf '    ebs:        %s %s  deleted at terminate\n' "$_vol" "$_dev"
            else
                printf '    !! ebs:     %s %s  DeleteOnTermination=FALSE -- SURVIVES\n' "$_vol" "$_dev"
            fi
        done
    fi

    _backing=unverified
    if [ -n "$_aip" ] && [ "$_aip" != "None" ] && [ -f "$HOME/.ssh/$KEY.pem" ]; then
        _backing=$(ssh -i "$HOME/.ssh/$KEY.pem" -o BatchMode=yes \
                     -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 \
                     "ec2-user@$_aip" "$PROBE_DATA_BACKING" 2>/dev/null) || _backing=unreachable
        [ -n "$_backing" ] || _backing=unreachable
    fi

    case "$_backing" in
        store*)
            printf '    /data:      %s  [instance store]\n' "${_backing#store }"
            printf '    PURGE  YES  cryptographic erase, performed by AWS: instance-store\n'
            printf '                volumes are encrypted with a host-held key destroyed at\n'
            printf '                termination. RECORDED here, not performed here -- this\n'
            printf '                script neither does nor can do it.\n' ;;
        mixed*)
            printf '    !! /data:   %s\n' "${_backing#mixed }"
            printf '    !! PURGE    NOT CLAIMED: a device backing /data is not an instance\n'
            printf '                store. EBS is deleted, not key-destroyed, so the NIST\n'
            printf '                Purge argument does not cover it.\n' ;;
        notmounted)
            printf '    /data:      not mounted -- nothing to attest\n' ;;
        *)
            printf '    !! /data:   COULD NOT VERIFY (%s)\n' "$_backing"
            printf '    !! PURGE    NOT CLAIMED: the backing device was never checked, so\n'
            printf '                this run cannot say what AWS key destruction covers.\n' ;;
    esac

    if [ "$_awiped" = "1" ]; then
        printf '    CLEAR  YES  /data overwritten before terminate (see the wipe record)\n'
    else
        printf '    CLEAR  no   --compliant-wipe overwrites /data first and writes a\n'
        printf '                timestamped record. It adds evidence, not safety.\n'
    fi
    if [ "${_survivors:-0}" -gt 0 ]; then
        printf '    !! %s volume(s) above outlive this instance and are not sanitized.\n' "$_survivors"
    fi
}



# wipe_data <instance-id> -- overwrite /data, then record that it happened.
#
# ⚠ BE CLEAR ABOUT WHAT THIS IS FOR. AWS already destroys instance-store data:
# the volumes are encrypted with a key held by the host and discarded when the
# instance terminates, which is CRYPTOGRAPHIC ERASE -- accepted by NIST SP 800-88
# Rev. 1 as "Purge", the stronger of its two sanitization levels. This function
# does not make the data safer than that.
#
# What it produces is EVIDENCE: a signed-by-timestamps record naming the host,
# the devices, their sizes, the method, the bytes written and a verification
# read-back. That is what an auditor asking "show me you sanitized it" wants, and
# it is the reason to run this even knowing the platform already handled it.
#
# ⚠ Honest limits, because a compliance artefact that overclaims is worse than
# none:
#   * An overwrite through the filesystem/array reaches only LBAs we can address.
#     SSD wear levelling and over-provisioning keep blocks we cannot name, so
#     NIST would call this **Clear**, not Purge. The Purge control here is AWS's
#     key destruction, not our zeros.
#   * DoD 5220.22-M's three passes were written for magnetic media and the DSS
#     withdrew it; NIST 800-88 supersedes it and considers multiple passes
#     unnecessary for flash. --wipe-passes exists because some checklists still
#     demand it, not because it helps.
#   * Cost is real: an 11 TB array at ~4 GB/s is ~45 min, and the instance bills
#     the whole time.
wipe_data() {
    _id=$1
    _ip=$(aws ec2 describe-instances --instance-ids "$_id" \
            --query 'Reservations[0].Instances[0].PublicIpAddress' --output text 2>/dev/null)
    if [ -z "$_ip" ] || [ "$_ip" = "None" ]; then
        echo "  WIPE SKIPPED for $_id: no reachable public IP" >&2
        return 1
    fi
    _pem="$HOME/.ssh/$KEY.pem"
    [ -f "$_pem" ] || { echo "  WIPE SKIPPED: no key at $_pem" >&2; return 1; }
    echo "  === compliant wipe on $_id ($_ip), $WIPE_PASSES pass(es)"
    # ⚠ Keepalives, because this is a LONG operation. Measured: 110 GB at
    # 113 MB/s on a c8gd.large is ~16 minutes, and an 11 TB array is closer to
    # an hour. Without ServerAlive* a quiet connection is dropped mid-wipe;
    # wipe_data then reports failure and refuses to terminate, while the remote
    # dd carries on regardless -- so you get a running instance, a half-done
    # wipe and no log. **[2026-09-02]**
    _out=$(ssh -i "$_pem" -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
               -o ConnectTimeout=20 -o ServerAliveInterval=30 \
               -o ServerAliveCountMax=120 "ec2-user@$_ip" "sudo sh -s" <<WIPEEOF
set -eu
PASSES=$WIPE_PASSES
# ⚠ Write the record to a file ON THIS HOST as it is produced, and only then
# stream it back. The first version accumulated it in a shell variable over ssh
# and wrote it out at the very end -- so when the connection dropped mid-wipe
# (which it did, on a 16-minute wipe) the overwrite completed and the EVIDENCE
# was lost. For a compliance feature that is precisely backwards: the artefact
# is the deliverable, and it must not be the most fragile part of the
# operation. It now survives a dropped connection and can be fetched later.
# **[2026-09-02]**
LOG=/var/tmp/clips-wipe-\$(date -u +%Y%m%dT%H%M%SZ).log
# POSIX fd juggling, NOT process substitution: the latter is a bashism and
# the remote is sudo sh. Keep the ssh channel on fd 3, send everything to the
# log, then restore and stream the log back at the end.
#
# NO BACKTICKS ANYWHERE IN THIS BLOCK. The here-doc delimiter is unquoted so
# the body is expanded locally, which means a backtick in a COMMENT is still
# command substitution. The previous wording quoted a bashism inside
# backticks and bash duly tried to RUN it, failing with
#   command substitution: syntax error near unexpected token '>'
# ...from a comment explaining how to avoid a bashism. The identical trap is
# already documented in provision.sh; it was repeated here anyway.
exec 3>&1
exec >"\$LOG" 2>&1
echo "logfile:    \$LOG   (on this host; survives a dropped connection)"
echo "instance:   $_id"
echo "host:       \$(hostname)   \$(uname -srm)"
echo "started:    \$(date -u +%Y-%m-%dT%H:%M:%SZ)"
if ! mountpoint -q /data; then
    echo "result:     NOTHING TO WIPE (/data not mounted)"
    exit 0
fi
DEV=\$(findmnt -no SOURCE /data)
SZ=\$(blockdev --getsize64 "\$DEV")
echo "mount:      /data -> \$DEV"
echo "size:       \$SZ bytes"
# ⚠ This takes a while and says so, because a silent half-hour looks like a
# hang. Rate varies hugely with instance size: a 2-vCPU box gets a small
# slice of the host NVMe (113 MB/s measured on c8gd.large) where a 48xlarge
# sees GB/s. The per-pass line below reports what actually happened.
# ⚠ Minutes via integer division printed "~0 min" for a 59 GB device at
# 1 GB/s, which reads like a broken estimate rather than a fast one. Report
# seconds and let the reader divide. Third time this class of bug has
# appeared here (see also "pulled 0 GB" and "0 GB free").
# Measured: instance-store WRITE bandwidth is ~1 MB/s per GB of store
# (c8gd.medium 59 GB/56 MB/s, .large 118/116, .xlarge 237/251), so the size
# cancels and a full-device overwrite takes ~1000 s on ANY size in the family.
# Not a guess -- two wipes on different instance sizes both took 1045 s.
echo "note:       overwriting \$(( SZ/1000000000 )) GB. Instance-store write bandwidth"
echo "            scales with store size (~1 MB/s per GB), so this takes about"
echo "            17-20 min on any size. Do not interrupt."
echo "members:"
if [ -e /proc/mdstat ] && grep -q "\$(basename \$DEV)" /proc/mdstat 2>/dev/null; then
    mdadm --detail "\$DEV" 2>/dev/null | awk '/\/dev\/nvme/{print "  " \$NF}'
else
    echo "  \$DEV"
fi
fuser -km /data 2>/dev/null || true
sleep 1
umount /data
P=1
while [ \$P -le \$PASSES ]; do
    # Pass 1 (and any single-pass run) is zeros: verifiable by reading back.
    # Intermediate passes of a multi-pass run use random, which is what the
    # old DoD pattern asked for; the LAST pass is always zeros so the
    # verification below means something.
    if [ \$P -eq \$PASSES ]; then SRC=/dev/zero; PAT=zeros; else SRC=/dev/urandom; PAT=random; fi
    T0=\$(date +%s)
    dd if=\$SRC of="\$DEV" bs=8M oflag=direct status=none 2>/dev/null || true
    T1=\$(date +%s)
    echo "pass \$P/\$PASSES:  \$PAT, \$(( SZ/1000000 )) MB in \$(( T1-T0 ))s"
    P=\$(( P + 1 ))
done
sync
# Verification: sample the head, the middle and the tail rather than reading
# the whole device back, which would double an already long operation.
BAD=0
for OFF in 0 \$(( SZ/2 )) \$(( SZ - 8388608 )); do
    NZ=\$(dd if="\$DEV" bs=1M count=8 skip=\$(( OFF/1048576 )) iflag=direct status=none 2>/dev/null \
          | tr -d '\\000' | wc -c)
    [ "\$NZ" -eq 0 ] || { echo "verify:     NON-ZERO at offset \$OFF (\$NZ bytes)"; BAD=1; }
done
[ \$BAD -eq 0 ] && echo "verify:     head/middle/tail read back as zeros"
echo "method:     dd oflag=direct over the whole block device, \$PASSES pass(es)"
echo "standard:   NIST SP 800-88 Rev.1 CLEAR (overwrite of addressable LBAs)."
echo "            PURGE is provided by AWS key destruction at terminate, not by this."
echo "finished:   \$(date -u +%Y-%m-%dT%H:%M:%SZ)"
exec 1>&3
cat "\$LOG"
WIPEEOF
    ) || {
        echo "  WIPE FAILED or CONNECTION DROPPED on $_id -- NOT terminating" >&2
        echo "    The overwrite may still be running on the host. The record is at" >&2
        echo "    /var/tmp/clips-wipe-*.log there; retrieve it with:" >&2
        echo "      ssh -i $_pem ec2-user@$_ip 'cat /var/tmp/clips-wipe-*.log'" >&2
        echo "    Check for a running dd before re-wiping:" >&2
        echo "      ssh -i $_pem ec2-user@$_ip 'pgrep -af \"dd if=/dev/zero\"'" >&2
        return 1
    }
    echo "$_out" | sed 's/^/    /'
    if [ -n "$WIPE_LOG" ]; then
        { echo "=== clips-rules-rebuild spot.sh compliant wipe ==="; echo "$_out"; echo; } >> "$WIPE_LOG"
        echo "    (appended to $WIPE_LOG)"
    fi
    return 0
}

case "${1:-}" in
    --connect)
        shift
        # No id: if exactly one spot instance is running, that is obviously the
        # one you meant. This is the common case -- "connect to my build box" --
        # and going through `--list | awk | xargs` for it is what forces ssh's
        # stdin to be a pipe and breaks interactive use in the first place.
        # Nothing here is piped, so ssh inherits the real terminal.
        if [ $# -eq 0 ] || case "${1:-}" in i-*) false ;; *) true ;; esac; then
            found=$(aws ec2 describe-instances \
                      --filters "Name=instance-state-name,Values=running" \
                                "Name=instance-lifecycle,Values=spot" \
                      --query 'Reservations[].Instances[].InstanceId' --output text)
            n=$(echo "$found" | wc -w | tr -d ' ')
            case "$n" in
                0) echo "  no spot instance is running" >&2; exit 1 ;;
                1) id=$found; echo "  (the only spot instance)" >&2 ;;
                *) echo "  $n spot instances are running; name one:" >&2
                   for i in $found; do echo "    $i" >&2; done
                   exit 1 ;;
            esac
        else
            id=$1; shift
        fi
        # State first: a stopped or terminated instance still resolves, and the
        # IP it reports is stale or empty. Saying which is more use than a
        # connection timeout thirty seconds later.
        state=$(aws ec2 describe-instances --instance-ids "$id" \
                  --query 'Reservations[0].Instances[0].State.Name' \
                  --output text 2>/dev/null || echo MISSING)
        case "$state" in
            running) ;;
            MISSING|"") echo "  no such instance: $id" >&2; exit 1 ;;
            *) echo "  $id is $state, not running" >&2; exit 1 ;;
        esac
        ip=$(aws ec2 describe-instances --instance-ids "$id" \
               --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
        key=$(aws ec2 describe-instances --instance-ids "$id" \
                --query 'Reservations[0].Instances[0].KeyName' --output text)
        if [ -z "$ip" ] || [ "$ip" = "None" ]; then
            echo "  $id has no public IP" >&2; exit 1
        fi
        # The key NAME comes from EC2, so this works for an instance launched
        # with a different key than this script's default.
        pem="$HOME/.ssh/$key.pem"
        [ -f "$pem" ] || { echo "  no key at $pem (instance uses key '$key')" >&2; exit 1; }
        echo "  $id -> $ip (key $key)" >&2
        # Decide about the pseudo-terminal explicitly.
        #
        # ssh asks for a PTY when no remote command is given, and warns
        # "Pseudo-terminal will not be allocated because stdin is not a terminal"
        # when it cannot have one -- which is exactly what happens under xargs,
        # where stdin is the pipe. It is only a warning and the command still
        # runs, but it appears once per host in a loop and looks like a fault.
        #
        #   interactive (a tty, no command)  -> -t, which is what you want
        #   anything else                    -> -T, no PTY, no warning
        if [ $# -eq 0 ] && [ -t 0 ]; then
            ptyflag=-t
        else
            ptyflag=-T
        fi
        # exec, so ssh owns the terminal: ^C and exit status behave as if it had
        # been typed directly.
        exec ssh $ptyflag -i "$pem" -o StrictHostKeyChecking=accept-new \
            "$SSH_USER@$ip" "$@" ;;
    --list)
        shift
        # SPOT ONLY by default. This script launches, connects to and terminates
        # spot instances, and --terminate refuses anything else -- so listing
        # on-demand instances alongside them invites piping an id into a command
        # that will refuse it. --all is there because "what else is running"
        # is a fair question, just not this command's default answer.
        want_spot=1
        tsv=0
        for a in "$@"; do
            case "$a" in
                --tsv) tsv=1 ;;
                --all) want_spot=0 ;;
                *) echo "unknown option for --list: $a" >&2; usage ;;
            esac
        done
        # One --filters option carrying every filter. Passing --filters twice
        # does not merge them -- the last wins -- so building the list once is
        # the difference between a filter applying and being silently dropped.
        if [ "$want_spot" = "1" ]; then
            set -- --filters "Name=instance-state-name,Values=pending,running" \
                             "Name=instance-lifecycle,Values=spot"
        else
            set -- --filters "Name=instance-state-name,Values=pending,running"
        fi
        # Column order is FIXED and documented in --help; a pipeline that says
        # $2 is broken silently by reordering. A list query, not a dict: --output
        # text sorts a dict's keys alphabetically, so {Id,Type,...} would emerge
        # in an order unrelated to how it was written.
        #   1 type  2 id  3 ip  4 lifecycle  5 name  6 launched  7 $/hr  8 spent
        #
        # $/hr and spent are APPENDED, never inserted: $1..$6 mean what they
        # meant before, so existing pipelines keep working.
        #
        # The price is fetched here rather than read off the launch, because the
        # SPOT PRICE MOVES while an instance runs -- the bid is not the charge.
        # AZ matters as much as type (i8g.2xlarge has run $0.2025 in us-east-1d
        # and $0.2283 in us-east-1a on the same day), so it is part of the cache
        # key. `spent` is uptime x the CURRENT rate: an estimate, not a bill,
        # and it says so in the header.
        _raw=$(aws ec2 describe-instances "$@" \
            --query 'Reservations[].Instances[].[InstanceType,InstanceId,PublicIpAddress,InstanceLifecycle,Tags[?Key==`Name`]|[0].Value,LaunchTime,Placement.AvailabilityZone]' \
            --output text)
        if [ -z "$_raw" ]; then
            exit 0
        fi
        # A file, because `... | while read` runs the loop in a subshell and a
        # cache built there would evaporate at the pipe.
        _pc=$(mktemp -t idzspot); trap 'rm -f "$_pc"' EXIT
        _now=$(date -u +%s)

        # LaunchTime arrives as 2026-09-03T16:07:47+00:00. GNU date parses it
        # directly; BSD/macOS date needs the offset stripped and an explicit
        # format. Try GNU first, fall back -- this script runs on both.
        _epoch() {
            _t=${1%Z}; _t=${_t%%+*}
            date -u -d "$1" +%s 2>/dev/null || \
            date -u -j -f "%Y-%m-%dT%H:%M:%S" "$_t" +%s 2>/dev/null || echo 0
        }

        # Rows are BUILT first and RENDERED after, because a bordered table
        # needs every value before it can size a column. The previous version
        # printf'd each row as it went and so could only manage ragged
        # fixed-width text -- which quietly threw away the boxed table that
        # `aws --output table` used to give, a regression nobody asked for.
        _rows=$(printf '%s\n' "$_raw" | while IFS="$(printf '\t')" read -r _ty _id _ip _life _nm _lt _az; do
            # ⚠ NEVER price a non-spot instance from spot history. With --all
            # this list includes on-demand instances, and quoting them a spot
            # rate would understate what they cost by roughly 3x -- a wrong
            # number is worse here than no number. Uptime is still meaningful,
            # so it is still shown.
            #
            # ⚠ _pr is assigned on EVERY branch. Leaving it unset for spot rows
            # tripped `set -u`, and worse, an earlier version let the previous
            # row's value leak in -- so under --all a spot instance inherited
            # "n/a" from the on-demand row above it.
            _key="$_ty|$_az"
            if [ "$_life" != "spot" ]; then
                _pr="n/a"
            else
                _pr=$(grep -F "$_key	" "$_pc" 2>/dev/null | head -1 | cut -f2)
                if [ -z "$_pr" ]; then
                    # ⚠ head -1, because --max-items is CLI-side pagination and
                    # makes the CLI print a NextToken on a SECOND line. Without
                    # it the price carried a newline and awk died with
                    # "newline in string 0.201400 / None...".
                    _pr=$(aws ec2 describe-spot-price-history \
                            --instance-types "$_ty" --availability-zone "$_az" \
                            --product-descriptions "$PRODUCT" --max-items 1 \
                            --query 'SpotPriceHistory[0].SpotPrice' --output text 2>/dev/null \
                          | head -1 | tr -d '[:space:]')
                    # ⚠ Leading '(' on the pattern. A case pattern's ')'
                    # inside $( ) is the classic POSIX ambiguity, and macOS
                    # /bin/sh (bash 3.2) reads it as closing the command
                    # substitution -- "syntax error near unexpected token `fi'".
                    # These same case statements parsed fine until the loop
                    # moved inside $( ) to collect rows for the table.
                    case "$_pr" in (""|None) _pr="?" ;; esac
                    printf '%s\t%s\n' "$_key" "$_pr" >> "$_pc"
                fi
            fi
            _st=$(_epoch "$_lt")
            if [ "$_st" = 0 ]; then
                _up="?"
            else
                _up=$(awk -v n="$_now" -v s="$_st" \
                        'BEGIN{h=int((n-s)/3600); m=int(((n-s)%3600)/60); printf "%dh%02dm", h, m}')
            fi
            if [ "$_pr" = "n/a" ]; then
                _sp="n/a"
            elif [ "$_pr" = "?" ] || [ "$_st" = 0 ]; then
                _sp="?"
            else
                _sp=$(awk -v n="$_now" -v s="$_st" -v p="$_pr" \
                        'BEGIN{printf "%.2f", (n-s)/3600.0*p}')
            fi
            if [ "$tsv" = "1" ]; then
                printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                    "$_ty" "$_id" "$_ip" "$_life" "$_nm" "$_lt" "$_pr" "$_sp"
            else
                # 4dp for reading; the TSV keeps the raw value for arithmetic.
                _prd=$(awk -v p="$_pr" 'BEGIN{ if (p+0==0) print p; else printf "%.4f", p }')
                case "$_sp" in
                    (n/a|\?) _spd="$_sp" ;;
                    (*)      _spd="\$$_sp" ;;
                esac
                printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                    "$_ty" "$_id" "$_ip" "$_life" "$_nm" "$_prd" "$_up" "$_spd"
            fi
        done)
        if [ "$tsv" = "1" ]; then
            printf '%s\n' "$_rows"
        else
            # The boxed table `aws --output table` produced, rendered here
            # because the $/hr and SPENT columns are computed and cannot come
            # back through the CLI. Widths are sized from the data, header
            # included, which is why every row must be in hand first.
            printf 'TYPE\tID\tIP\tLIFE\tNAME\t$/HR\tUP\tSPENT~\n%s\n' "$_rows" | awk -F'\t' '
                { for (i = 1; i <= NF; i++) { c[NR, i] = $i
                      if (length($i) > w[i]) w[i] = length($i) }
                  if (NF > nf) nf = NF; n = NR }
                function rule(  i, s) { s = "+"
                    for (i = 1; i <= nf; i++) { s = s sep(w[i] + 2) "+" } return s }
                function sep(k,  i, s) { s = ""; for (i = 0; i < k; i++) s = s "-"; return s }
                function row(r,  i, s) { s = "|"
                    for (i = 1; i <= nf; i++) s = s sprintf(" %-*s |", w[i], c[r, i])
                    return s }
                END {
                    tw = length(rule()) - 2
                    print sep(tw + 2)
                    printf "|%*s%s%*s|\n", int((tw - 15) / 2), "", "DescribeInstances",
                           tw - 15 - int((tw - 15) / 2) - 2, ""
                    print rule(); print row(1); print rule()
                    for (r = 2; r <= n; r++) print row(r)
                    print rule()
                }'
        fi
        exit 0 ;;
    # ---------------------------------------------------------------------------

--terminate)
        shift
        # ⚠ Parse the wipe flags HERE. This branch exits before the launch
        # option loop further down ever runs, so a flag handled only there is
        # silently swallowed as an instance id -- which is exactly what
        # happened: `--terminate <id> --compliant-wipe` terminated the instance
        # without wiping and without complaining. An unknown -flag is now a hard
        # error rather than something mistaken for an id. **[2026-09-02]**
        _ids=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --compliant-wipe) WIPE=1; shift ;;
                --wipe-passes)    WIPE_PASSES=${2:-1}; shift 2 ;;
                --wipe-log)       WIPE_LOG=${2:-}; shift 2 ;;
                -*) echo "unknown option after --terminate: $1" >&2; exit 2 ;;
                *)  _ids="$_ids $1"; shift ;;
            esac
        done
        set -- $_ids
        [ $# -gt 0 ] || usage
        # ⚠ SPOT ONLY. This script exists to manage throwaway build boxes, and a
        # terminate is irreversible -- an instance store is gone the moment it
        # stops, and an on-demand instance is far more likely to be something
        # somebody cares about. So every id is checked against EC2 first and
        # anything without InstanceLifecycle == "spot" is refused BY NAME.
        #
        # Checked one at a time rather than in a batch: a single
        # terminate-instances call with a mixed list either kills them all or
        # fails as a unit, and neither is what you want when one of them was a
        # typo.
        rc=0
        for id in "$@"; do
            life=$(aws ec2 describe-instances --instance-ids "$id" \
                     --query 'Reservations[0].Instances[0].InstanceLifecycle' \
                     --output text 2>/dev/null || echo MISSING)
            name=$(aws ec2 describe-instances --instance-ids "$id" \
                     --query 'Reservations[0].Instances[0].Tags[?Key==`Name`]|[0].Value' \
                     --output text 2>/dev/null)
            case "$life" in
                spot)
                    # ⚠ Fail closed, EXPLICITLY. This was
                    #     [ "$WIPE" -eq 1 ] && wipe_data "$id"
                    # which happens to abort before the terminate only because
                    # wipe_data is the last command of an AND-OR list and set -e
                    # catches it there. Correct today, and silently wrong the
                    # moment anyone reorders the line -- at which case a failed
                    # wipe would be followed by a terminate, destroying the disk
                    # and the evidence together. Say it outright instead.
                    if [ "$WIPE" -eq 1 ]; then
                        if ! wipe_data "$id"; then
                            echo "  NOT terminating $id: the wipe did not complete." >&2
                            rc=1
                            continue
                        fi
                    fi
                    # Attest BEFORE the terminate call: the host must still be
                    # reachable to verify what /data is on. Afterwards it is not,
                    # and the claim would fall back to "could not verify" on every
                    # run -- which is honest but useless.
                    _aip=$(aws ec2 describe-instances --instance-ids "$id" \
                             --query 'Reservations[0].Instances[0].PublicIpAddress' \
                             --output text 2>/dev/null)
                    attest_sanitization "$id" "$_aip" "$WIPE"
                    aws ec2 terminate-instances --instance-ids "$id" \
                        --query 'TerminatingInstances[].{Id:InstanceId,Was:PreviousState.Name,Now:CurrentState.Name}' \
                        --output table ;;
                MISSING|None\ *|"")
                    echo "  REFUSING $id: cannot read it (wrong account or region?)" >&2
                    rc=1 ;;
                *)
                    echo "  REFUSING $id ${name:+($name) }: lifecycle is \"$life\", not spot." >&2
                    echo "    This script only terminates spot instances. An on-demand or" >&2
                    echo "    reserved instance is somebody's, not a build box. Use the" >&2
                    echo "    console if you really mean it." >&2
                    rc=1 ;;
            esac
        done
        exit $rc ;;
esac

while [ $# -gt 0 ]; do
    case "$1" in
        --type) TYPE=${2:-}; shift 2 ;;
        --ami) AMI=${2:-}; shift 2 ;;
        --key) KEY=${2:-}; shift 2 ;;
        --sg) SG=${2:-}; shift 2 ;;
        --user-data) USER_DATA=${2:-}; shift 2 ;;
        --windows)
            # Convenience bundle: Windows pricing + the AL2023 default user is wrong.
            # The AMI and the userdata still have to be passed explicitly, because
            # there is no single "right" Windows AMI to hardcode.
            PRODUCT="Windows"; SSH_USER="Administrator"; shift ;;
        --product) PRODUCT=${2:-}; shift 2 ;;
        --iam-profile) IAM_PROFILE=${2:-}; shift 2 ;;
        --compliant-wipe) WIPE=1; shift ;;
        --wipe-passes) WIPE_PASSES=${2:-1}; shift 2 ;;
        --wipe-log) WIPE_LOG=${2:-}; shift 2 ;;
        --no-iam) IAM_PROFILE=""; shift ;;
        --subnet) SUBNET=${2:-}; shift 2 ;;
        --name) NAME=${2:-}; shift 2 ;;
        --root-gb) ROOT_GB=${2:-}; shift 2 ;;
        --no-wait) WAIT=0; shift ;;
        --dry-run) DRY=1; shift ;;
        --plan) PLAN=1; shift ;;
        --min-discount) MIN_DISCOUNT=${2:-}; shift 2 ;;
        --max-price) MAX_PRICE=${2:-}; shift 2 ;;
        --price) PRICE_ONLY=1; shift ;;
        --tsv) TSV=1; shift ;;
        -h|--help) usage ;;
        *) echo "unknown option: $1" >&2; usage ;;
    esac
done

command -v aws >/dev/null || { echo "aws cli not found" >&2; exit 1; }

# Root device name comes from the AMI. Hardcoding /dev/xvda works today and
# breaks silently on an AMI that uses /dev/sda1 -- the mapping is ignored and you
# get the default size instead of the one asked for.
ROOT_DEV=$(aws ec2 describe-images --image-ids "$AMI" \
             --query 'Images[0].RootDeviceName' --output text)
[ "$ROOT_DEV" != "None" ] || { echo "cannot read AMI $AMI" >&2; exit 1; }

# --- what does it cost right now? --------------------------------------------
#
# Spot prices are published per AVAILABILITY ZONE and they diverge a lot: at the
# time of writing is4gen.medium was $0.0209 in us-east-1a and $0.0377 in
# us-east-1c, an 80% spread for identical hardware. Picking the cheapest zone is
# free money, so this does it by default rather than taking whatever zone the
# security group's first subnet happens to sit in.
# ⚠ grep for a leading digit before sorting. --max-items makes the CLI print a
# trailing NextToken line, which in text output is the word "None" -- and
# `sort -n` scores that as zero and hands it back as the cheapest price. The
# gates below then compared against "None" and refused every launch, while the
# table underneath showed perfectly good prices.
# ⚠ --start-time is what makes this the CURRENT price. ✓ FIXED [2026-12-19]
# Without it, describe-spot-price-history returns recent price-CHANGE EVENTS,
# and `sort -n | head -1` then picks the cheapest MOMENT in that window rather
# than the price now. Measured: this quoted i8g.2xlarge at $0.235000 from
# 2026-12-18T20:00 while us-east-1d was actually $0.238500 — 22 hours stale, and
# low by 1.5%. Across the 9 types in provision.md it under-reported by 2-5%
# consistently, because a window's minimum is biased low by construction.
#
# That is not cosmetic: SPOT_PRICE below feeds --max-price and --min-discount,
# so a stale-low figure could pass a ceiling the launch would actually exceed.
#
# With --start-time now the API returns one current row per AZ; the dedup is
# kept as belt-and-braces rather than load-bearing.
ZONES=$(aws ec2 describe-spot-price-history --instance-types "$TYPE" \
          --product-descriptions "$PRODUCT" \
          --start-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
          --query 'SpotPriceHistory[].[SpotPrice,AvailabilityZone]' --output text 2>/dev/null \
        | grep -E '^[0-9]' | sort -n | awk '!seen[$2]++')
CHEAP=$(echo "$ZONES" | head -1)
SPOT_PRICE=$(echo "$CHEAP" | awk '{print $1}')
SPOT_AZ=$(echo "$CHEAP" | awk '{print $2}')
[ -n "$SPOT_PRICE" ] || { echo "no spot price for $TYPE" >&2; exit 1; }

# On-demand is NOT in the EC2 API -- it lives in the Pricing API, which is a
# separate service with its own permission and only answers on the us-east-1
# endpoint. If that call is denied, --min-discount cannot be evaluated and the
# script says which action to add rather than guessing at a rate. A hardcoded
# table would go stale silently, which is worse than not answering.
OND=$(aws pricing get-products --region us-east-1 --service-code AmazonEC2 --max-items 10 \
        --filters "Type=TERM_MATCH,Field=instanceType,Value=$TYPE" \
                  "Type=TERM_MATCH,Field=regionCode,Value=${SPOT_AZ%?}" \
                  "Type=TERM_MATCH,Field=operatingSystem,Value=Linux" \
                  "Type=TERM_MATCH,Field=tenancy,Value=Shared" \
                  "Type=TERM_MATCH,Field=preInstalledSw,Value=NA" \
                  "Type=TERM_MATCH,Field=capacitystatus,Value=Used" \
        --query 'PriceList' --output json 2>/dev/null \
      | python3 -c '
# ⚠ Parse the JSON, and look at SEVERAL products, not just the first.
#
# Two traps here. PriceList entries are JSON STRINGS, so the CLIs --query cannot
# reach inside them and a shell pipeline over them is guesswork -- grepping for
# "USD" and a number worked for is4gen.medium and silently returned nothing for
# i4g.large. And --max-items 1 returns whichever SKU the API lists first, which
# is not always the one carrying the hourly rate: m7g.2xlarge parsed to nothing
# until this looked past the first entry.
#
# Take the lowest positive USD hourly rate across the products returned.
import json, sys
try:
    entries = json.load(sys.stdin) or []
except Exception:
    sys.exit(0)
best = None
for e in entries:
    d = json.loads(e) if isinstance(e, str) else e
    for term in d.get("terms", {}).get("OnDemand", {}).values():
        for dim in term.get("priceDimensions", {}).values():
            if dim.get("unit") != "Hrs":
                continue
            usd = dim.get("pricePerUnit", {}).get("USD")
            try:
                v = float(usd)
            except (TypeError, ValueError):
                continue
            if v > 0 and (best is None or v < best):
                best = v
if best is not None:
    print(f"{best:.10f}")
')

# ⚠ In --tsv mode this summary goes to STDERR. It is for a human; stdout in that
# mode belongs to the columns, and a stray line at the top silently becomes a row
# in whatever is parsing it.
if [ "$TSV" = "1" ]; then exec 3>&2; else exec 3>&1; fi
if [ -n "$OND" ]; then
    DISCOUNT=$(awk -v s="$SPOT_PRICE" -v o="$OND" 'BEGIN{printf "%.0f", (1 - s/o) * 100}')
    echo "  $TYPE: spot \$$SPOT_PRICE/hr in $SPOT_AZ, on-demand \$$OND -- ${DISCOUNT}% off" >&3
else
    DISCOUNT=""
    echo "  $TYPE: spot \$$SPOT_PRICE/hr in $SPOT_AZ (on-demand rate unavailable)" >&3
fi

if [ "$PRICE_ONLY" = "1" ]; then
    #   1 az   2 price
    if [ "$TSV" = "1" ]; then
        aws ec2 describe-spot-price-history --instance-types "$TYPE" \
            --product-descriptions "$PRODUCT" --max-items 20 \
            --query 'SpotPriceHistory[].[AvailabilityZone,SpotPrice]' --output text \
          | grep -E '^[a-z]' | sort -u -k1,1
    else
        aws ec2 describe-spot-price-history --instance-types "$TYPE" \
            --product-descriptions "$PRODUCT" --max-items 20 \
            --query 'SpotPriceHistory[].{AZ:AvailabilityZone,Price:SpotPrice}' --output table
    fi
    exit 0
fi

# ⚠ This checks only the CHEAPEST zone, as an early exit: if even that one fails
# the threshold, no zone can pass and there is no point continuing. The gate is
# applied AGAIN per zone in the launch loop, because the loop may fall through to
# a more expensive zone and a threshold that was checked once against the best
# price is not a threshold at all.
if [ -n "$MAX_PRICE" ]; then
    if awk -v s="$SPOT_PRICE" -v m="$MAX_PRICE" 'BEGIN{exit !(s > m)}'; then
        echo "  REFUSING: even the cheapest zone (\$$SPOT_PRICE/hr) is above the" >&2
        echo "            --max-price of \$$MAX_PRICE" >&2
        exit 3
    fi
fi

if [ -n "$MIN_DISCOUNT" ]; then
    if [ -z "$DISCOUNT" ]; then
        cat >&2 <<EOF
  CANNOT EVALUATE --min-discount: the on-demand rate is unavailable.
  The Pricing API is a separate service; this identity needs:

      pricing:GetProducts   (read-only, no resource scoping)

  Until then use --max-price, which needs no extra permission:
      $0 --type $TYPE --max-price <dollars-per-hour>
EOF
        exit 3
    fi
    if [ "$DISCOUNT" -lt "$MIN_DISCOUNT" ]; then
        echo "  REFUSING: even the cheapest zone (${DISCOUNT}% off) is below the" >&2
        echo "            --min-discount of ${MIN_DISCOUNT}%" >&2
        exit 3
    fi
fi

# ⚠ A subnet is REQUIRED here, not optional.
#
# This account has no default VPC, so omitting --subnet-id fails with
# "VPCIdNotSpecified: No default VPC for this user. GroupName is only supported
# for EC2-Classic and default VPC" -- a message that talks about EC2-Classic and
# security group NAMES while the actual problem is the missing subnet. Caught by
# --dry-run before it ever cost anything, which is the reason --dry-run exists.
#
# Rather than hardcode one, derive it from the security group's own VPC: the SG
# already pins the VPC, so any subnet in it is consistent by construction.
SUBNET_EXPLICIT=$SUBNET
VPC_FOR_SUBNET=$(aws ec2 describe-security-groups --group-ids "$SG" \
                   --query 'SecurityGroups[0].VpcId' --output text)
if [ -z "$SUBNET" ]; then
    VPC=$(aws ec2 describe-security-groups --group-ids "$SG" \
            --query 'SecurityGroups[0].VpcId' --output text)
    [ "$VPC" != "None" ] || { echo "cannot read security group $SG" >&2; exit 1; }
    # Prefer a subnet in the cheapest zone; fall back to any subnet in the VPC
    # if that zone has none, because a cheap price in a zone you cannot launch
    # into is worth nothing.
    SUBNET=$(aws ec2 describe-subnets \
               --filters "Name=vpc-id,Values=$VPC" "Name=availability-zone,Values=$SPOT_AZ" \
               --query 'Subnets[0].SubnetId' --output text 2>/dev/null)
    if [ -z "$SUBNET" ] || [ "$SUBNET" = "None" ]; then
        SUBNET=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC" \
                   --query 'Subnets[0].SubnetId' --output text)
        echo "  subnet: $SUBNET (no subnet in $SPOT_AZ; using another zone)"
    else
        echo "  subnet: $SUBNET in $SPOT_AZ (cheapest zone)"
    fi
    [ "$SUBNET" != "None" ] || { echo "no subnet in $VPC" >&2; exit 1; }
fi

echo "=== requesting $TYPE spot ($AMI, root $ROOT_GB GB on $ROOT_DEV)"
set -- --image-id "$AMI" --instance-type "$TYPE" --key-name "$KEY" \
       --security-group-ids "$SG" \
       --instance-market-options 'MarketType=spot' \
       --block-device-mappings "DeviceName=$ROOT_DEV,Ebs={VolumeSize=$ROOT_GB,DeleteOnTermination=true}" \
       --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$NAME}]"
if [ -n "$USER_DATA" ]; then
    [ -f "$USER_DATA" ] || { echo "no user-data file at $USER_DATA" >&2; exit 1; }
    # file:// so the CLI base64-encodes it; passing the text inline would need
    # manual encoding and breaks on anything with a newline or a quote.
    set -- "$@" --user-data "file://$USER_DATA"
fi
if [ -n "$IAM_PROFILE" ]; then
    set -- "$@" --iam-instance-profile "Name=$IAM_PROFILE"
fi

if [ "$DRY" = "1" ]; then
    # EC2 validates permissions and parameters and refuses to launch. The
    # success case is an ERROR string, which is confusing enough to be worth
    # translating rather than passing through.
    # The subnet is supplied by the launch loop below, so the dry run has to
    # add one itself -- validating without it fails on VPCIdNotSpecified, which
    # says nothing about the request being checked.
    if aws ec2 run-instances --dry-run "$@" --subnet-id "$SUBNET" 2>&1 | grep -q "DryRunOperation"; then
        echo "  request is valid; nothing launched"
        exit 0
    fi
    echo "  request REJECTED:" >&2
    aws ec2 run-instances --dry-run "$@" --subnet-id "$SUBNET" 2>&1 | tail -2 >&2
    exit 1
fi

# ⚠ The cheapest zone and a zone with CAPACITY are different questions, and the
# cheapest one is often cheap precisely because it is nearly full.
# InsufficientInstanceCapacity is a normal spot outcome, not a misconfiguration --
# AWS even names the zones that would work. So walk the price-ordered list rather
# than failing on the first.
# Every zone this VPC has a subnet in, cheapest first, then any that the price
# history did not mention.
#
# ⚠ The two lists are not the same, and the mismatch runs in both directions.
# Price history can cover zones this VPC has no subnet in, and it omits zones it
# does have -- a zone with no recent spot activity simply has no rows
# (us-east-1e is the current example: unpriced, but usable). Walking only the
# priced list silently rules out a usable zone, which matters exactly when
# capacity is tight and every option counts.
#
# ⚠ Do not hardcode which zones are reachable; derive it, as below. This VPC had
# no subnet in us-east-1a or us-east-1f until 2026-09-01, and that gap was not
# cosmetic: us-east-1f prices some types ~2.3x below every zone that WAS
# reachable, so a --price quote naming 1f was quoting a zone we could not launch
# in. Both now have subnets and the discount is real again. Note also that
# another VPC has its own us-east-1f subnet; filtering by the security group's
# VPC (VPC_FOR_SUBNET) is what keeps that one out.
_priced=$(echo "$ZONES" | awk '{print $2}')
_all_zones=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_FOR_SUBNET" \
               --query 'Subnets[].AvailabilityZone' --output text 2>/dev/null | tr '\t' '\n')
_order=""
for _z in $_priced; do
    echo "$_all_zones" | grep -qx "$_z" && _order="$_order $_z"
done
for _z in $_all_zones; do
    echo "$_order" | tr ' ' '\n' | grep -qx "$_z" || _order="$_order $_z"
done

if [ "$PLAN" = "1" ]; then
    echo "  zones that would be tried, in order:"
fi

ID=""
for _z in $_order; do
    _price=$(echo "$ZONES" | awk -v z="$_z" '$2==z{print $1}')
    [ -n "$_price" ] || _price="unpriced"
    _sub=$(aws ec2 describe-subnets \
             --filters "Name=vpc-id,Values=$VPC_FOR_SUBNET" "Name=availability-zone,Values=$_z" \
             --query 'Subnets[0].SubnetId' --output text 2>/dev/null)
    [ -n "$_sub" ] && [ "$_sub" != "None" ] || continue
    if [ -n "$SUBNET_EXPLICIT" ] && [ "$_sub" != "$SUBNET" ]; then continue; fi

    # The threshold applies to the zone actually being launched into, not to the
    # one that happened to be cheapest when the script started.
    if [ "$_price" != "unpriced" ]; then
        if [ -n "$MAX_PRICE" ] && awk -v s="$_price" -v m="$MAX_PRICE" 'BEGIN{exit !(s > m)}'; then
            echo "  $_z: \$$_price/hr is above --max-price \$$MAX_PRICE, skipping" >&2
            continue
        fi
        if [ -n "$MIN_DISCOUNT" ] && [ -n "$OND" ]; then
            _d=$(awk -v s="$_price" -v o="$OND" 'BEGIN{printf "%.0f", (1 - s/o) * 100}')
            if [ "$_d" -lt "$MIN_DISCOUNT" ]; then
                echo "  $_z: ${_d}% off is below --min-discount ${MIN_DISCOUNT}%, skipping" >&2
                continue
            fi
        fi
    elif [ -n "$MAX_PRICE" ] || [ -n "$MIN_DISCOUNT" ]; then
        # ⚠ A zone with no price history cannot be checked against a threshold.
        # Skipping it is the conservative reading of "do not launch above X":
        # an unknown price is not a price under the limit.
        echo "  $_z: no price history, cannot honour the threshold -- skipping" >&2
        continue
    fi

    if [ "$PLAN" = "1" ]; then
        printf '    %-12s %-18s %s\n' "$_z" "$_sub" \
            "$([ "$_price" = unpriced ] && echo unpriced || echo "\$$_price/hr")"
        continue
    fi
    _out=$(aws ec2 run-instances "$@" --subnet-id "$_sub" \
             --query 'Instances[0].InstanceId' --output text 2>&1) && {
        ID=$_out
        echo "  launched in $_z at \$$_price/hr ($_sub)"
        break
    }
    case "$_out" in
        *InsufficientInstanceCapacity*)
            echo "  $_z: no capacity at \$$_price/hr, trying the next zone" >&2 ;;
        *)
            echo "  $_z: $(echo "$_out" | tail -1)" >&2
            break ;;
    esac
done
if [ "$PLAN" = "1" ]; then exit 0; fi
[ -n "$ID" ] || { echo "  no zone had capacity for $TYPE" >&2; exit 1; }
echo "  instance: $ID"

[ "$WAIT" = "1" ] || { echo "  (not waiting; $0 --list to check)"; exit 0; }

echo "=== waiting for it to run"
aws ec2 wait instance-running --instance-ids "$ID"
IP=$(aws ec2 describe-instances --instance-ids "$ID" \
       --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
echo "  $ID is up at $IP"

# Running is not the same as sshable: sshd starts later. Poll rather than
# printing a command that will fail for the next thirty seconds.
echo "=== waiting for ssh"
i=0
while [ $i -lt 40 ]; do
    if ssh -i "$HOME/.ssh/$KEY.pem" -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
           -o ConnectTimeout=5 "ec2-user@$IP" true 2>/dev/null; then
        echo "  ssh is up"
        break
    fi
    i=$((i + 1)); sleep 5
done

cat <<EOF

  ready:

    ./provision.sh --host $IP --key ~/.ssh/$KEY.pem
    ssh -i ~/.ssh/$KEY.pem ec2-user@$IP

  when you are done -- IT BILLS UNTIL YOU DO:

    $0 --terminate $ID
EOF

}   # end parsed-before-run guard
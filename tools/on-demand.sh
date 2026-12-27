#!/usr/bin/env bash
#
# on-demand.sh -- launch and tear down a SINGLE on-demand EC2 host, deterministically.
#
# WHY THIS EXISTS, SEPARATELY FROM spot.sh
#
# spot.sh is the right tool most of the time: cheaper, and its --terminate deliberately
# REFUSES anything that is not a spot instance ("an on-demand or reserved instance is
# somebody's, not a build box"). That refusal is correct and must not be weakened. But
# some jobs should not be on spot at all:
#
#   * a long job on a thin pool. On 2026-12-23 a Windows c6a.xlarge was reclaimed with
#     `instance-terminated-no-capacity` four minutes into a 15-minute MSVC build. The
#     Spot Advisor said <5% interruption, which is about how often a RUNNING instance is
#     reclaimed; the placement score said 3/10 in every AZ, which is about whether
#     capacity exists at all. The second number was the one that mattered.
#   * anything where losing the run costs more than the price difference. Windows
#     c6a.xlarge: $0.337/hr on-demand vs ~$0.205 spot. Over 15 minutes that is 11 cents
#     against 7.
#
# Everything here was hand-typed at least twice before it became a script, and each time
# something was forgotten. The whole point is that none of it is retyped again.
#
# WHAT IT ENCODES
#
#   * --instance-initiated-shutdown-behavior terminate. ⚠ Without this a `shutdown`
#     inside the guest STOPS the instance, and a stopped on-demand instance keeps
#     billing its EBS volume indefinitely.
#   * a dead-man switch appended to the user-data, so the host kills itself even if the
#     operator loses contact entirely.
#   * an explicit --subnet-id derived from the security group's VPC. ⚠ This account has
#     NO default VPC, so run-instances fails with VPCIdNotSpecified without one.
#   * --associate-public-ip-address, without which there is no way in.
#   * a real on-demand price quote from the Pricing API. ⚠ Do NOT reuse spot.sh's
#     on-demand column: only its spot side is product-aware, so for Windows it prints the
#     LINUX on-demand price and a nonsensical negative discount.
#   * a launch receipt plus a per-run random token, which is what makes teardown safe.
#
# THE TEARDOWN CONTRACT -- read this before changing anything below
#
# It can only ever terminate an instance THIS SCRIPT CREATED. Proving that needs more
# than an instance id, because an id is just a string someone can mistype. FIVE things
# must agree before a single terminate call is made:
#
#   1. a local receipt exists for that id, written at launch;
#   2. the LIVE instance carries the tag OnDemandRunToken whose value equals the random
#      token in that receipt. The token is generated per launch and never reused, so a
#      match is proof of provenance that survives a mistyped id. THIS IS THE PRIMARY
#      PROOF; the rest are defence in depth;
#   3. every other immutable fact matches the receipt -- lifecycle (must be on-demand,
#      not spot), AMI, instance type, launch time, Name tag;
#   4. the name is inside this repo's namespace: BOTH the receipt name and the live Name
#      tag must start with OD_NAME_PREFIX ("clips-"). Checked on both sides so that even
#      a hand-written or corrupted receipt cannot name a host belonging to something
#      else. Enforced at launch too, so such a host cannot be created in the first place;
#   5. the live instance carries ManagedBy=tools/on-demand.sh, the tag this script stamps
#      at launch. ⚠ That tag was written from the first version but never READ until
#      2026-12-23 -- a tag you set and never check proves nothing.
#
# Any mismatch is a hard refusal that names the failing check. There is no --force, no
# wildcard, and no "terminate all": the id handed to terminate-instances is the one read
# back from the verified receipt, never the one typed on the command line.
#
# ⚠ Deliberately NOT a safety feature: the prefix is not what makes this safe on its own.
# A name is guessable and reusable, so anyone could name a host "clips-whatever". The
# token is the evidence; the prefix bounds what the script will even look at.
#
# Usage:
#   ./on-demand.sh --price  --type c6a.xlarge [--windows]
#   ./on-demand.sh --launch --type c6a.xlarge --windows --user-data F [--dry-run]
#   ./on-demand.sh --list
#   ./on-demand.sh --orphans          # report tagged hosts with no local receipt
#   ./on-demand.sh --terminate [<instance-id>]
#
set -euo pipefail

REGION=${CLIPS_OD_REGION:-$(aws configure get region 2>/dev/null || echo us-east-1)}
KEY=${CLIPS_OD_KEY:-lion}
SG=${CLIPS_OD_SG:-sg-13b79d75}
TYPE=${CLIPS_OD_TYPE:-c6a.xlarge}
ROOT_GB=${CLIPS_OD_ROOT_GB:-80}
# ⚠ EVERY host this script touches must be named with this prefix, and it is a
# CONSTANT, not an environment variable, on purpose. Making it configurable would let a
# stray CLIPS_OD_NAME_PREFIX in a shell turn the guard off exactly when it matters. It is
# enforced twice: at launch, so a host can never be created outside the namespace, and at
# teardown, against BOTH the receipt and the live Name tag.
#
# It is defence in depth, not the primary proof -- OnDemandRunToken is that. A name is
# guessable and reusable; a per-launch random token is neither. But a name prefix answers
# a different question cheaply: "could this script, even with a corrupted receipt, ever
# consider an instance belonging to something else?" With the prefix, no.
OD_NAME_PREFIX=clips-
NAME=${CLIPS_OD_NAME:-clips-on-demand}
DEADMAN_MIN=${CLIPS_OD_DEADMAN_MIN:-75}
# Receipts live OUTSIDE the repo: they are machine-local operational state, not source,
# and must never end up in a commit.
STATE_DIR=${CLIPS_OD_STATE:-$HOME/.clips-on-demand}
AMI=""
USER_DATA=""
WINDOWS=0
DRY_RUN=0
ASSUME_YES=0

die()  { printf 'on-demand.sh: %s\n' "$*" >&2; exit 1; }
note() { printf '  %s\n' "$*"; }

usage() {
	sed -n '1,60p' "$0" | sed 's/^# \{0,1\}//'
	exit 1
}

need_aws() {
	command -v aws >/dev/null 2>&1 || die "aws CLI not found"
	aws sts get-caller-identity --query Account --output text >/dev/null 2>&1 \
		|| die "aws credentials are not usable (sts get-caller-identity failed)"
}

# ---------------------------------------------------------------- price

# ⚠ The Pricing API is the only product-aware source. operatingSystem=Windows changes the
# answer by roughly 2x for the same instance type (licensing).
od_price() {
	local os=Linux
	[ "$WINDOWS" = 1 ] && os=Windows
	aws pricing get-products --region us-east-1 --service-code AmazonEC2 \
		--filters "Type=TERM_MATCH,Field=instanceType,Value=$TYPE" \
		          "Type=TERM_MATCH,Field=operatingSystem,Value=$os" \
		          "Type=TERM_MATCH,Field=tenancy,Value=Shared" \
		          "Type=TERM_MATCH,Field=preInstalledSw,Value=NA" \
		          "Type=TERM_MATCH,Field=capacitystatus,Value=Used" \
		          "Type=TERM_MATCH,Field=location,Value=US East (N. Virginia)" \
		--query 'PriceList[0]' --output text 2>/dev/null \
	| python3 -c '
import json,sys
raw = sys.stdin.read().strip()
if not raw:
    print("unknown"); sys.exit(0)
p = json.loads(raw)
for t in p["terms"]["OnDemand"].values():
    for d in t["priceDimensions"].values():
        print(f'"'"'{float(d["pricePerUnit"]["USD"]):.4f}'"'"')
        sys.exit(0)
print("unknown")'
}

cmd_price() {
	need_aws
	local p; p=$(od_price)
	local os=Linux; [ "$WINDOWS" = 1 ] && os=Windows
	note "$TYPE ($os, $REGION): \$$p/hr on-demand"
	if [ "$p" != "unknown" ]; then
		note "  1h=\$$(python3 -c "print(f'{$p:.2f}')")  4h=\$$(python3 -c "print(f'{$p*4:.2f}')")  24h=\$$(python3 -c "print(f'{$p*24:.2f}')")"
	fi
	note "⚠ on-demand is NOT reclaimed. Compare against spot only when losing the run is cheap."
}

# ---------------------------------------------------------------- launch

resolve_ami() {
	[ -n "$AMI" ] && { echo "$AMI"; return; }
	[ "$WINDOWS" = 1 ] || die "no --ami given and --windows not set, so there is no default to resolve"
	# ⚠ NOT `aws ssm get-parameter`: that is the documented one-liner for this and it is
	# AccessDenied for this account's IAM user (no ssm:GetParameter).
	aws ec2 describe-images --region "$REGION" --owners amazon \
		--filters "Name=name,Values=Windows_Server-2022-English-Full-Base-*" \
		          "Name=state,Values=available" \
		--query 'reverse(sort_by(Images,&CreationDate))[0].ImageId' --output text
}

resolve_subnet() {
	local vpc
	vpc=$(aws ec2 describe-security-groups --region "$REGION" --group-ids "$SG" \
	      --query 'SecurityGroups[0].VpcId' --output text 2>/dev/null) \
		|| die "could not read security group $SG"
	[ "$vpc" = "None" ] && die "security group $SG has no VPC"
	# Most free addresses wins; any subnet works for on-demand, unlike spot where the AZ
	# choice is a capacity gamble.
	aws ec2 describe-subnets --region "$REGION" --filters "Name=vpc-id,Values=$vpc" \
		--query 'reverse(sort_by(Subnets,&AvailableIpAddressCount))[0].SubnetId' --output text
}

cmd_launch() {
	need_aws
	case "$NAME" in
		"$OD_NAME_PREFIX"*) : ;;
		*) die "refusing to launch: --name '$NAME' does not start with '$OD_NAME_PREFIX'.
  Every host this script manages lives in that namespace, so that teardown can never even
  consider an instance belonging to something else. Pick a name like ${OD_NAME_PREFIX}win-build." ;;
	esac
	[ -n "$USER_DATA" ] || die "--user-data is required: the security group opens TCP 22 only, and a stock Windows AMI has no ssh server, so the bootstrap is the ONLY way in"
	[ -f "$USER_DATA" ] || die "--user-data file not found: $USER_DATA"

	local ami subnet price token ud
	ami=$(resolve_ami);      [ -n "$ami" ] && [ "$ami" != "None" ] || die "could not resolve an AMI"
	subnet=$(resolve_subnet); [ -n "$subnet" ] && [ "$subnet" != "None" ] || die "could not resolve a subnet"
	price=$(od_price)
	# 32 hex chars from the kernel CSPRNG. This is the ownership proof; it must never be
	# derived from anything guessable or reused between launches.
	token=$(od_token)

	# The dead-man switch is appended, not merged: whatever the caller's bootstrap does,
	# this is the last thing in the file.
	ud=$(mktemp -t on-demand-ud); cp "$USER_DATA" "$ud"
	if [ "$WINDOWS" = 1 ]; then
		{
			printf '\n'
			printf '# --- appended by tools/on-demand.sh: dead-man switch -------------------\n'
			printf '# Launched with --instance-initiated-shutdown-behavior terminate, so this\n'
			printf '# TERMINATES rather than stopping. A stopped on-demand instance keeps\n'
			printf '# billing its EBS volume, which is the failure mode this guards against.\n'
			printf 'shutdown /s /t %s\n' "$((DEADMAN_MIN * 60))"
		} >> "$ud"
	else
		{
			printf '\n'
			printf '# --- appended by tools/on-demand.sh: dead-man switch -------------------\n'
			printf 'shutdown -h +%s\n' "$DEADMAN_MIN"
		} >> "$ud"
	fi

	note "type     : $TYPE  (\$$price/hr on-demand, NOT reclaimable)"
	note "ami      : $ami"
	note "subnet   : $subnet   (vpc derived from $SG; this account has no default VPC)"
	note "root     : ${ROOT_GB} GB gp3, delete-on-termination"
	note "name     : $NAME"
	note "dead-man : shutdown after ${DEADMAN_MIN} min, behaviour=terminate"
	note "token    : $token"

	if [ "$DRY_RUN" = 1 ]; then
		note "DRY RUN -- nothing launched. The call would be:"
		cat <<EOF
    aws ec2 run-instances --region $REGION \\
      --image-id $ami --instance-type $TYPE --key-name $KEY \\
      --security-group-ids $SG --subnet-id $subnet --associate-public-ip-address \\
      --block-device-mappings '[{"DeviceName":"/dev/sda1","Ebs":{"VolumeSize":$ROOT_GB,"VolumeType":"gp3","DeleteOnTermination":true}}]' \\
      --instance-initiated-shutdown-behavior terminate \\
      --user-data file://$ud \\
      --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=$NAME},{Key=OnDemandRunToken,Value=$token},{Key=ManagedBy,Value=tools/on-demand.sh}]'
EOF
		rm -f "$ud"
		return 0
	fi

	if [ "$ASSUME_YES" != 1 ]; then
		printf '  launch this on-demand instance at $%s/hr? [y/N] ' "$price"
		local reply; read -r reply
		case "$reply" in y|Y|yes|YES) ;; *) rm -f "$ud"; die "aborted" ;; esac
	fi

	local id
	id=$(aws ec2 run-instances --region "$REGION" \
		--image-id "$ami" --instance-type "$TYPE" --key-name "$KEY" \
		--security-group-ids "$SG" --subnet-id "$subnet" --associate-public-ip-address \
		--block-device-mappings "[{\"DeviceName\":\"/dev/sda1\",\"Ebs\":{\"VolumeSize\":$ROOT_GB,\"VolumeType\":\"gp3\",\"DeleteOnTermination\":true}}]" \
		--instance-initiated-shutdown-behavior terminate \
		--user-data "file://$ud" \
		--tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$NAME},{Key=OnDemandRunToken,Value=$token},{Key=ManagedBy,Value=tools/on-demand.sh}]" \
		--query 'Instances[0].InstanceId' --output text)
	rm -f "$ud"
	[ -n "$id" ] && [ "$id" != "None" ] || die "run-instances returned no instance id"

	# ⚠ Write the receipt BEFORE anything else can fail. An instance with no receipt
	# cannot be torn down by this script, so a crash between launch and receipt is the
	# one way to orphan a billing host.
	mkdir -p "$STATE_DIR"
	local launched
	launched=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$id" \
	           --query 'Reservations[0].Instances[0].LaunchTime' --output text)
	cat > "$STATE_DIR/$id.receipt" <<EOF
instance_id=$id
token=$token
region=$REGION
instance_type=$TYPE
ami=$ami
name=$NAME
subnet=$subnet
launch_time=$launched
deadman_min=$DEADMAN_MIN
price_per_hour=$price
created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
	note "instance : $id   (receipt: $STATE_DIR/$id.receipt)"

	local ip=None i
	for i in $(seq 1 30); do
		ip=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$id" \
		     --query 'Reservations[0].Instances[0].PublicIpAddress' --output text 2>/dev/null || echo None)
		[ "$ip" != "None" ] && [ -n "$ip" ] && break
		sleep 2
	done
	note "ip       : $ip"
	note ""
	note "⚠ IT BILLS UNTIL TERMINATED. When finished:"
	note "    $0 --terminate $id"
}

od_token() { python3 -c 'import secrets; print(secrets.token_hex(16))'; }

# ---------------------------------------------------------------- list

cmd_list() {
	need_aws
	local found=0 f
	shopt -s nullglob
	for f in "$STATE_DIR"/*.receipt; do
		found=1
		# shellcheck disable=SC1090
		local instance_id token region instance_type name launch_time price_per_hour
		instance_id=$(sed -n 's/^instance_id=//p' "$f")
		token=$(sed -n 's/^token=//p' "$f")
		region=$(sed -n 's/^region=//p' "$f")
		price_per_hour=$(sed -n 's/^price_per_hour=//p' "$f")
		local state live_token
		state=$(aws ec2 describe-instances --region "$region" --instance-ids "$instance_id" \
		        --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null || echo "gone")
		live_token=$(aws ec2 describe-instances --region "$region" --instance-ids "$instance_id" \
		        --query 'Reservations[0].Instances[0].Tags[?Key==`OnDemandRunToken`]|[0].Value' \
		        --output text 2>/dev/null || echo "none")
		local ok="token MISMATCH"
		[ "$live_token" = "$token" ] && ok="token ok"
		local r_name_l; r_name_l=$(sed -n 's/^name=//p' "$f")
		case "$r_name_l" in
			"$OD_NAME_PREFIX"*) : ;;
			*) ok="$ok, OUTSIDE $OD_NAME_PREFIX" ;;
		esac
		printf '  %-21s %-13s %-14s $%s/hr  %s\n' "$instance_id" "$state" "$ok" "$price_per_hour" "$(basename "$f")"
	done
	shopt -u nullglob
	[ "$found" = 0 ] && note "no receipts in $STATE_DIR -- this script has launched nothing, or everything is torn down"
	note ""
	note "⚠ This lists ONLY instances with a local receipt. It is not an inventory:"
	note "  use 'aws ec2 describe-instances' or './tools/spot.sh --list --all' for that."
	return 0
}

# ---------------------------------------------------------------- recover

# ⚠ REPORT ONLY. THIS DOES NOT REBUILD RECEIPTS, AND MUST NOT.
#
# An earlier version of this command rebuilt a lost receipt from the instance's own tags.
# That was wrong, and the reasoning is worth keeping because it is easy to re-invent:
#
#   * the receipt's value is that it was written AT LAUNCH, so comparing it to the live
#     instance is independent evidence. A receipt copied FROM the instance can only ever
#     match. It is a tautology wearing the costume of a verification, and --terminate
#     --yes would then act on it as though something had been checked.
#   * it also implied the token was protecting something it was not. See below.
#
# THIS SCRIPT IS NOT A SECURITY BOUNDARY, AND THE TOKEN IS NOT A SECRET.
#
# Any process holding ec2:TerminateInstances can terminate anything in the account,
# with or without this script, and OnDemandRunToken is a plainly readable tag --
# ec2:DescribeInstances returns it to anyone. IAM is the only access control here.
#
# What the token actually buys is protection against OPERATOR ERROR, which is the failure
# mode that has actually happened: a mistyped or stale instance id, a copy-pasted id from
# a different run, a receipt left over from last week. For those, requiring the live
# instance to carry a per-launch random tag is a strong check, because the id you typed
# and the token you did not type must agree. It is a correctness mechanism, not a
# security one, and the distinction matters when deciding what may be automated.
#
# So: a lost receipt means the host must be terminated DELIBERATELY, by hand, exactly as
# for a host this script never launched. This command only makes that easy to notice,
# which is the real operational need -- finding a billing host nobody is watching. The
# backstop underneath it all is the dead-man switch: with no receipt, no report and
# nobody looking, the instance still shuts down and terminates itself.
cmd_orphans() {
	need_aws
	local rows
	rows=$(aws ec2 describe-instances --region "$REGION" \
		--filters "Name=tag:ManagedBy,Values=tools/on-demand.sh" \
		          "Name=instance-state-name,Values=pending,running,stopping,stopped" \
		--query 'Reservations[].Instances[].[InstanceId,State.Name,InstanceType,LaunchTime,Tags[?Key==`Name`]|[0].Value]' \
		--output text 2>/dev/null || true)

	if [ -z "$rows" ]; then
		note "no live instances tagged ManagedBy=tools/on-demand.sh in $REGION"
		note ""
		note "⚠ A billing host that is NOT tagged was not created by this script. It will"
		note "  not appear here and must be dealt with directly:"
		note "    aws ec2 describe-instances --filters Name=instance-state-name,Values=running"
		return 0
	fi

	local orphans=0 total=0 id state type launch name
	while IFS=$'"'"'\t'"'"' read -r id state type launch name; do
		[ -n "$id" ] || continue
		total=$((total + 1))
		if [ -f "$STATE_DIR/$id.receipt" ]; then
			printf '  %-21s %-10s %-12s receipt present\n' "$id" "$state" "$name"
		else
			orphans=$((orphans + 1))
			printf '  %-21s %-10s %-12s ⚠ NO RECEIPT (launched %s)\n' "$id" "$state" "$name" "$launch"
		fi
	done <<<"$rows"

	note ""
	note "$total tagged instance(s), $orphans without a local receipt"
	if [ "$orphans" -gt 0 ]; then
		note ""
		note "⚠ This script will NOT terminate those: a receipt written at launch is what"
		note "  makes its verification meaningful, and rebuilding one from the instance"
		note "  would just be comparing the instance against itself. Terminate each one"
		note "  deliberately, having confirmed by eye that it is yours to kill:"
		note "    aws ec2 terminate-instances --region $REGION --instance-ids <id>"
		note "  They also carry a dead-man switch and will self-terminate eventually."
	fi
	return 0
}

# ---------------------------------------------------------------- terminate

# The careful part. Every refusal below is a case that would otherwise terminate
# somebody else's instance.
cmd_terminate() {
	need_aws
	local want="${1:-}" receipt

	if [ -n "$want" ]; then
		receipt="$STATE_DIR/$want.receipt"
		[ -f "$receipt" ] || die "refusing: no receipt for '$want' in $STATE_DIR.
  This script only terminates instances IT launched, and the receipt is the record of
  that. If this really is a host you started by hand, terminate it deliberately with
  'aws ec2 terminate-instances --instance-ids $want' so the decision is explicit."
	else
		shopt -s nullglob
		local all=( "$STATE_DIR"/*.receipt )
		shopt -u nullglob
		[ "${#all[@]}" -eq 0 ] && die "no receipts in $STATE_DIR: nothing to terminate"
		[ "${#all[@]}" -gt 1 ] && die "refusing: ${#all[@]} receipts exist, so '--terminate' with no id is ambiguous.
  Name the instance explicitly. Current receipts:
$(printf '    %s\n' "${all[@]}")"
		receipt="${all[0]}"
	fi

	local r_id r_token r_region r_type r_ami r_name r_launch
	r_id=$(sed -n 's/^instance_id=//p' "$receipt")
	r_token=$(sed -n 's/^token=//p' "$receipt")
	r_region=$(sed -n 's/^region=//p' "$receipt")
	r_type=$(sed -n 's/^instance_type=//p' "$receipt")
	r_ami=$(sed -n 's/^ami=//p' "$receipt")
	r_name=$(sed -n 's/^name=//p' "$receipt")
	r_launch=$(sed -n 's/^launch_time=//p' "$receipt")
	[ -n "$r_id" ] && [ -n "$r_token" ] || die "receipt $receipt is malformed (no instance_id/token)"

	# ⚠ From here on the ONLY id used is $r_id, read back from the receipt. The id typed
	# on the command line is never passed to the AWS call -- it only chose the receipt.
	local live
	live=$(aws ec2 describe-instances --region "$r_region" --instance-ids "$r_id" \
	       --query 'Reservations[0].Instances[0].[State.Name,InstanceLifecycle,ImageId,InstanceType,LaunchTime,Tags[?Key==`OnDemandRunToken`]|[0].Value,Tags[?Key==`Name`]|[0].Value,Tags[?Key==`ManagedBy`]|[0].Value]' \
	       --output text 2>/dev/null || true)

	if [ -z "$live" ]; then
		note "$r_id no longer exists; archiving the receipt"
		mkdir -p "$STATE_DIR/done"; mv "$receipt" "$STATE_DIR/done/"
		return 0
	fi

	local l_state l_life l_ami l_type l_launch l_token l_name l_managed
	read -r l_state l_life l_ami l_type l_launch l_token l_name l_managed <<<"$live"

	if [ "$l_state" = "terminated" ] || [ "$l_state" = "shutting-down" ]; then
		note "$r_id is already $l_state; archiving the receipt"
		mkdir -p "$STATE_DIR/done"; mv "$receipt" "$STATE_DIR/done/"
		return 0
	fi

	local fails=()
	# 1. ownership proof. A random per-launch token the live instance must carry.
	[ "$l_token" = "$r_token" ] || fails+=("OnDemandRunToken tag '$l_token' != receipt token '$r_token'")
	# 2. never touch a spot instance: that is spot.sh's job and its own safety rules.
	case "$l_life" in
		spot) fails+=("instance lifecycle is 'spot' -- use ./tools/spot.sh --terminate instead") ;;
		None|"") : ;;
		*) fails+=("unexpected instance lifecycle '$l_life'") ;;
	esac
	# 3. immutable facts. Cheap, and they catch a receipt that has been edited or a
	#    (theoretical) id reuse.
	[ "$l_ami"    = "$r_ami" ]    || fails+=("ImageId '$l_ami' != receipt '$r_ami'")
	[ "$l_type"   = "$r_type" ]   || fails+=("InstanceType '$l_type' != receipt '$r_type'")
	[ "$l_launch" = "$r_launch" ] || fails+=("LaunchTime '$l_launch' != receipt '$r_launch'")
	[ "$l_name"   = "$r_name" ]   || fails+=("Name tag '$l_name' != receipt '$r_name'")
	# 4. the namespace guard, checked on BOTH sides. A corrupted or hand-written receipt
	#    still cannot name something outside the prefix.
	case "$r_name" in
		"$OD_NAME_PREFIX"*) : ;;
		*) fails+=("receipt name '$r_name' is outside the '$OD_NAME_PREFIX' namespace") ;;
	esac
	case "$l_name" in
		"$OD_NAME_PREFIX"*) : ;;
		*) fails+=("live Name tag '$l_name' is outside the '$OD_NAME_PREFIX' namespace") ;;
	esac
	# 5. the tag this script stamps at launch. Set since the first version, but it was
	#    never verified until 2026-12-23 -- a tag you write and never read proves nothing.
	[ "$l_managed" = "tools/on-demand.sh" ] \
		|| fails+=("ManagedBy tag '$l_managed' != 'tools/on-demand.sh'")

	if [ "${#fails[@]}" -gt 0 ]; then
		printf 'on-demand.sh: REFUSING to terminate %s -- it is not provably ours.\n' "$r_id" >&2
		printf '  %s\n' "${fails[@]}" >&2
		printf '  No terminate call was made. Nothing here is overridable by design:\n' >&2
		printf '  if this instance should die, do it deliberately and by hand.\n' >&2
		exit 1
	fi

	note "verified $r_id: token, lifecycle, ami, type, launch time, name and ManagedBy all"
	note "  match the receipt written at launch"
	if [ "$ASSUME_YES" != 1 ]; then
		printf '  terminate %s (%s, %s)? [y/N] ' "$r_id" "$r_type" "$r_name"
		local reply; read -r reply
		case "$reply" in y|Y|yes|YES) ;; *) die "aborted; instance still running and still billing" ;; esac
	fi

	aws ec2 terminate-instances --region "$r_region" --instance-ids "$r_id" \
		--query 'TerminatingInstances[0].[InstanceId,CurrentState.Name]' --output text | sed 's/^/  /'

	# ⚠ Verify, do not trust the exit code. spot.sh says the same thing for the same
	# reason: a successful API call is not a terminated instance.
	local i st=unknown
	for i in $(seq 1 30); do
		st=$(aws ec2 describe-instances --region "$r_region" --instance-ids "$r_id" \
		     --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null || echo gone)
		case "$st" in terminated|shutting-down|gone) break ;; esac
		sleep 2
	done
	note "state now: $st"
	case "$st" in
		terminated|shutting-down|gone)
			mkdir -p "$STATE_DIR/done"; mv "$receipt" "$STATE_DIR/done/"
			note "receipt archived to $STATE_DIR/done/" ;;
		*)
			die "instance is still '$st' after the terminate call -- CHECK MANUALLY, it is still billing" ;;
	esac
}

# ---------------------------------------------------------------- args

[ $# -gt 0 ] || usage
ACTION=""
while [ $# -gt 0 ]; do
	case "$1" in
		--launch)    ACTION=launch; shift ;;
		--terminate) ACTION=terminate; shift
		             if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then TARGET=$1; shift; fi ;;
		--list)      ACTION=list; shift ;;
		--orphans)   ACTION=orphans; shift ;;
		--price)     ACTION=price; shift ;;
		--type)      TYPE=${2:?--type needs a value}; shift 2 ;;
		--ami)       AMI=${2:?--ami needs a value}; shift 2 ;;
		--user-data) USER_DATA=${2:?--user-data needs a value}; shift 2 ;;
		--name)      NAME=${2:?--name needs a value}; shift 2 ;;
		--root-gb)   ROOT_GB=${2:?--root-gb needs a value}; shift 2 ;;
		--deadman-min) DEADMAN_MIN=${2:?--deadman-min needs a value}; shift 2 ;;
		--windows)   WINDOWS=1; shift ;;
		--dry-run)   DRY_RUN=1; shift ;;
		--yes)       ASSUME_YES=1; shift ;;
		-h|--help)   usage ;;
		*)           die "unknown option: $1" ;;
	esac
done

case "$ACTION" in
	launch)    cmd_launch ;;
	terminate) cmd_terminate "${TARGET:-}" ;;
	list)      cmd_list ;;
	orphans)   cmd_orphans ;;
	price)     cmd_price ;;
	*)         usage ;;
esac

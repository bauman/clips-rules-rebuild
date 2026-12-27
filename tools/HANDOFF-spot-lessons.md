# Handoff: spot capacity, and Windows hosts — lessons for `spot.sh`

**For the upstream copy of these scripts (`idzip-c/examples/spot.sh`, `provision.sh`).**
Written 2026-12-22 from a day of real use in `clips-rules-rebuild`, which runs a port of
them. Nothing here is specific to CLIPS; all of it is about the launcher.

Two findings worth porting back, one costly and one new capability.

---

## 1. `spot.sh` optimises for price and is blind to capacity — and it knows it

The script already carries this comment:

> ⚠ The cheapest zone and a zone with CAPACITY are different questions, and the cheapest
> one is often cheap precisely because it is nearly full.

It is correct, and the script then does nothing about it: `_order` is built
**price-ascending**, so the cheapest AZ is tried *first*. The warning describes the bug and
the code implements it.

### What that cost

Launching Windows build hosts in `us-east-1`:

| attempt | type | AZ chosen | outcome |
|---|---|---|---|
| 1 | `m6i.xlarge` | us-east-1f (cheapest) | **reclaimed after 6½ min** |
| 2 | `m6i.large` | us-east-1d | **reclaimed after ~30 min**, mid-compile |
| 3 | `m6i.large` **on-demand** | us-east-1d | ran to completion |

Attempt 2 lost a ~25-minute MSVC install. Both reclaims were
`Server.SpotInstanceTermination` — capacity, not price, not a bid.

### Both signals were available beforehand

**Spot placement score** — capacity likelihood 1–10, per AZ:

```sh
aws ec2 get-spot-placement-scores --instance-types m6i.large --target-capacity 1 \
  --single-availability-zone --region-names us-east-1 \
  --query 'SpotPlacementScores[].[AvailabilityZoneId,Score]' --output text
```

> ⚠ **Returns AZ *IDs* (`use1-az5`), not names, and the mapping differs per account.**
> Resolve it with `aws ec2 describe-availability-zones --query
> 'AvailabilityZones[].[ZoneId,ZoneName]'`. In the account used here
> `use1-az5` = **us-east-1f** — which scored **1/10** while every other AZ scored 3, and is
> precisely where the price-first ordering sent attempt 1.

**Spot Instance Advisor** — interruption frequency, and **broken out by OS**, which the
placement score is not. A plain JSON file: no API call, no IAM permission.

```sh
curl -s https://spot-bid-advisor.s3.amazonaws.com/spot-advisor-data.json
# ['spot_advisor'][region][OS][type] -> {"r": <range index>, "s": <% savings>}
# ranges: 0=<5%  1=5-10%  2=10-15%  3=15-20%  4=>20%
```

Measured that day, `us-east-1`:

| type | OS | interruption | savings |
|---|---|---|---|
| `c7g.xlarge` | Linux | **5-10%** | 62% |
| `m6i.large` | Windows | **>20%** | 45% |
| `m6i.xlarge` | Windows | **>20%** | 45% |
| `c6a.xlarge` | Windows | **<5%** | 40% |

⚠ **The lesson is NOT "Windows spot is unreliable."** It is *"`m6i` Windows is
unreliable."* `c6a.xlarge` is four bands better for five points less savings. Meanwhile the
Linux runs that same day used `c7g.xlarge` (5–10%) and both completed — the same script,
the same account, the same hour. **Type choice, not spot itself, decided the outcome.**

Note the two sources disagree in a useful way: placement score said "3 everywhere,
1 in 1f" with no OS dimension, while the advisor said ">20% for this type on Windows."
The advisor is the better predictor for a specific type+OS; the score is better for
choosing *where*. Use both.

### Suggested change

Add a `--capacity` preflight that prints, for the requested type, the per-AZ placement
score (names resolved) and the advisor interruption band for the relevant OS — and
consider ordering `_order` by score, with price as the tiebreak, behind a flag so the
cheap-and-cheerful default is preserved. At minimum, **warn** when launching a `>20%` type.

A rule of thumb worth encoding in the skill:

- short job, cheap type, trivial restart → spot, don't overthink it
- long job (a 25-min toolchain install, a full matrix) → check the advisor band first
- `>20%` band **and** a long job → pick a better type, or go on-demand

---

## 2. Windows hosts work, and need five things the Linux path does not

`spot.sh` needed only three small additions to support Windows: `--user-data FILE`,
`--product DESC` (spot pricing is per-OS), and a `--windows` convenience bundle
(`--product Windows` + `Administrator` as the ssh user). The rest is user-data.

A working bootstrap is in this repo at `tools/win-bootstrap.ps1` — installs OpenSSH Server,
injects the authorized key, sets PowerShell as the ssh shell, then Chocolatey + git + cmake
(and optionally VS Build Tools). It is modelled on `idzip-c`'s own
`honeypot/collector-win-agent.ps1`, which is where the OpenSSH sequence was first worked out.

### Traps, all hit for real

- ⚠ **If the SG opens 22 and not 3389, user-data is the ONLY way in.** A stock Windows AMI
  has no ssh server, so a bootstrap that fails to install OpenSSH leaves a host you can
  only throw away. Keep that script boring and **do not** harden away password auth — the
  honeypot agent's own hard-won rule, *never remove the last access path*, applies double
  when there is no console.
- ⚠ **Spot pricing is per-OS.** Windows runs ~3x Linux for the same type (licensing):
  `m6i.large` was $0.1043/hr Windows vs $0.0350/hr Linux. Quoting `Linux/UNIX` for a
  Windows host understates it threefold.
- ⚠ **Only the SPOT half of pricing is product-aware.** The on-demand figure comes from the
  Linux price list, so the "% off" column and `--min-discount` are wrong on Windows — it
  printed `-9% off`, because Windows spot legitimately exceeds *Linux* on-demand. Use
  `--max-price`, never `--min-discount`, on Windows.
- ⚠ **`[IO.File]::ReadAllText` ignores PowerShell's `cd`.** .NET keeps its own process
  working directory, so relative paths silently resolve against `C:\Users\Administrator`.
  Use absolute paths in every remote script.
- ⚠ **The sshd session's PATH predates Chocolatey**, because sshd starts before choco runs.
  `git` and `cmake` are "not recognized" over ssh even though they are installed — call
  them by full path, or restart sshd after provisioning.
- ⚠ **sshd silently refuses `administrators_authorized_keys`** unless the ACL is
  Administrators + SYSTEM only with inheritance removed, and a BOM in the file breaks it
  with no useful message. Write with `[System.IO.File]::WriteAllText(..., ASCIIEncoding)`,
  then `icacls <file> /inheritance:r /grant Administrators:F /grant SYSTEM:F`.
- ⚠ **Windows user-data is capped at 16 KB and cannot be gzipped** (EC2Launch parses the
  XML tags directly), unlike Linux cloud-init.
- ⚠ **Windows first boot is slow** — ~6-8 min before ssh answers, even though OpenSSH is
  installed first. Budget for it before concluding something failed.

---

## 3. Four process lessons, cheaper to inherit than to repeat

- ⚠ **A readiness poller MUST check instance liveness, not just the ready marker.** The
  first `until ssh ... Test-Path marker; do sleep; done` loop could not distinguish *slow*
  from *dead*: when the host was reclaimed, it spun against a terminated instance forever
  while the operator reported "still provisioning". Add a state check each iteration and
  bail on anything but `running`:

  ```sh
  st=$(aws ec2 describe-instances --instance-ids $ID \
         --query 'Reservations[0].Instances[0].State.Name' --output text)
  [ "$st" = running ] || { echo "GONE (state=$st)"; exit 2; }
  ```

- ⚠ **On Windows, `Start-Process` does NOT detach from an ssh session.** Windows OpenSSH
  tears down the child process tree when the session closes — there is no init to inherit the
  orphan, unlike Unix `nohup`. A build launched that way is killed the instant the ssh
  command returns, and the symptom is indistinguishable from "still starting up": an empty
  redirected log, no build directories, no error anywhere. Use `schtasks /create ... /ru
  SYSTEM` if genuine detachment is needed — or don't detach at all, since the only reason to
  was surviving a reclaim, which on-demand removes.

- ⚠ **A completion poller must key on something the polling channel does not itself
  produce.** Watching for `Get-Process powershell` to reach 0 can never succeed when the ssh
  session being polled *through* is itself powershell (`DefaultShell`). The success condition
  was unreachable by construction — the same shape as the liveness bug above: a watcher that
  cannot report the thing it exists to report. Prefer a marker file the work writes last,
  plus an independent liveness check.

- ⚠ **On-demand needs its own kill switch.** `spot.sh --terminate` deliberately refuses
  non-spot instances (*"an on-demand or reserved instance is somebody's, not a build
  box"*) — correct, but it means an on-demand fallback has no teardown path and is easy to
  forget at ~$0.19/hr. Arm the host to kill itself:
  `--instance-initiated-shutdown-behavior terminate` **plus** a `shutdown /s /t <secs>` in
  the user-data, and `DeleteOnTermination=true` on the root volume. Note the pairing is
  required: an OS shutdown on on-demand only *stops* the instance by default, and a stopped
  instance keeps billing for its EBS.

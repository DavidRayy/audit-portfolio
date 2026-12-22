# SMART CONTRACT AUDIT REPORT: TreasuryDAO

## 1. EXECUTIVE SUMMARY

This report presents the results of the `TreasuryDAO` smart contract
audit conducted in August 2026. The contract combines governance
functionality (proposals, voting, and execution) and treasury
functionality (asset custody and distribution) into a single contract.
The audit was conducted over several sessions and covered the on-chain
code and, to a limited extent, the governance and off-chain operational
attack surfaces.

Summary of findings:

-   Critical: 1
-   High: 2
-   Medium: 5
-   Low: 1
-   Info: 0
-   **Total: 9**

The most critical unresolved vulnerability is the combination of three
vectors in the proposal-execution path: voting without block snapshots
(flash-loan vulnerability), no target whitelist in `execute()`, and no
on-chain timelock. This combination enables treasury drainage with very
little capital and no reaction window. One major finding (R-02), related
to quorum calculation, was successfully fixed during the audit. However,
one quorum-related invariant remains in `FAIL_KNOWN_LIMITATION` status
because of an updated implementation expectation, not because of a new
vulnerability.

Overall risk assessment: the protocol is **NOT READY** for production
with substantial real funds until three architectural changes are
implemented: an on-chain timelock, a target whitelist in `execute()`,
and block snapshots for voting. The primary recommendation is to conduct
an off-chain governance/operational security audit in parallel, because
approximately 72--76% of crypto losses in 2025--2026 originated from
key-management compromises and off-chain governance attacks.

------------------------------------------------------------------------

## 2. SCOPE & METHODOLOGY

-   **File/contract audited:** `TreasuryDAO.sol` (single contract)
-   **Version/commit:** NOT SPECIFIED
-   **Out of scope:** External governance-token contracts, third-party
    contracts interacting with TreasuryDAO, and in-depth off-chain
    infrastructure review (see the Template B note below).

Important notes for the client:

-   This on-chain audit does **NOT** deeply cover multisig operational
    security. Topics such as key management, sign-off procedures, and
    seed-phrase storage were discussed only to a limited extent outside
    this report.
-   The off-chain governance/operational security audit was conducted on
    a limited basis in a separate session and does not replace an
    in-depth review by a dedicated security team.
-   Industry data for 2025--2026 indicates that most losses by value
    (approximately 72--76%) originate from operational compromises and
    off-chain governance, rather than purely on-chain code bugs. The
    client is strongly advised to conduct an operational audit in
    parallel or beforehand.
-   This contract contains both a governance module and a treasury. The
    `emergencyWithdrawAll` function allows an administrator to withdraw
    100% of the treasury without an on-chain timelock. This is one of
    the highest-risk areas identified; mitigation through a timelock,
    circuit breaker, or daily cap is strongly recommended before
    accepting real funds.
-   The protocol has no bridge or cross-chain component; therefore,
    OWASP 2026 category SC06 does not apply.
-   The contract does not use a proxy or upgradeability pattern;
    therefore, OWASP 2026 category SC10 does not apply.

Tools and methods used:

-   Static analysis: Slither and Aderyn (COMPLETED)
-   Manual review of every state-changing entry point
-   Invariant testing: Foundry (COMPLETED; results are in a separate
    document)
-   Fuzzing: Foundry invariant test suite with six invariants

Execution results:

-   Static analysis was COMPLETED, and each finding was cross-checked.
-   Invariant testing was COMPLETED. The original execution results show
    five invariants PASS and one invariant FAIL with status
    `FAIL_KNOWN_LIMITATION` (see Section 4 for details).

The audit was conducted with the assistance of an AI-assisted analysis
pipeline (HERMES), combined with static analysis and manual
verification.

------------------------------------------------------------------------

## 3. SYSTEM OVERVIEW

The `TreasuryDAO` architecture consists of a single main contract that
combines three functional domains. The governance domain manages the
proposal lifecycle: `propose()` creates proposals with arbitrary
targets; `vote()`/`delegateVote()` accumulate votes using the governance
token balance in real time; and `execute()` calls the proposal target if
quorum and majority requirements are met. The treasury domain manages
assets: `depositToken()` accepts ERC20 deposits, while
`withdrawTreasury()`, `withdrawETH()`, and `emergencyWithdrawAll()`
allow administrators to withdraw assets with full authority. The admin
domain manages system parameters, such as administrator replacement
through `changeAdmin()`.

**Fund flow:** Users deposit ERC20 tokens through `depositToken()`.
Governance proposals can invoke arbitrary calls through `execute()`,
while the admin multisig can withdraw funds at any time through
`emergencyWithdrawAll()` without a delay.

Protocol invariants defined:

-   `quorumReachable` --- the quorum threshold must always be
    achievable. Status: `FAIL_KNOWN_LIMITATION` (Option A decision,
    approved by David). Note: although the quorum formula is correct
    (`totalSupply() - balanceOf(address(this))`), one fuzzing scenario
    involving a large mint to a single holder shows that the largest
    individual holder cannot always meet quorum by themselves. This is a
    design decision, not a vulnerability, because quorum is calculated
    from collective participation rather than from a single holder.

Assumptions used during the review:

-   The governance token is a standard ERC20 with reliable `balanceOf()`
    and `totalSupply()` functions. The mock token used in testing
    satisfies this assumption.
-   No vesting or lockup system locks supply outside this contract.
-   The admin multisig is a trusted entity that correctly follows its
    off-chain sign-off process.
-   TreasuryDAO will interact with standard ERC20 tokens. Non-standard
    tokens with anomalous return-data behavior were tested and are
    handled safely by the `_safeTransfer`/`_safeTransferFrom` helpers.

------------------------------------------------------------------------

## 4. FINDINGS

### C-01 \| Critical \| Business Logic + Access Control \| `execute()` + Voting Without Snapshots

**Location:** `TreasuryDAO.sol` --- combination of `propose()`
(approximately line 84), `vote()`/`delegateVote()` (approximately lines
113--135 and 137--162), and `execute()` (approximately line 144).

**Description:** A combination of three vectors: (1) `delegateVote`
double-counting (see R-01); (2) real-time use of `balanceOf(msg.sender)`
without snapshots, making the system vulnerable to flash loans; and (3)
`execute()` performs an arbitrary call `{value, data}` to any target
without a whitelist and without an on-chain timelock. **PARTIAL_FIX:**
non-zero `value` is now blocked (`require value == 0` in `propose()` and
hardcoded `value: 0` in `execute()`), but target whitelisting, voting
snapshots, and an on-chain timelock have not yet been implemented.

**Impact:** The economic attack path may allow the treasury to be
drained with very little capital. Once voting closes, execution occurs
instantly, with no reaction window. An attacker can create a proposal
targeting an external contract and use empty data to receive an asset
transfer (ERC20 tokens deposited and sent to the target, or interaction
with another malicious contract).

**Code snippet:**

``` solidity
function execute(uint256 id) external {
    Proposal storage p = proposals[id];
    require(p.startTime != 0, "proposal not found");
    require(!p.canceled, "canceled");
    require(!p.executed, "already executed");
    require(
        block.timestamp > p.startTime + VOTING_PERIOD,
        "voting still active"
    );

    uint256 totalSupply = govToken.totalSupply();
    uint256 locked = govToken.balanceOf(address(this));
    uint256 effectiveSupply = totalSupply >= locked ? totalSupply - locked : 0;
    uint256 quorum = (effectiveSupply * QUORUM_BPS) / 10000;
    require(p.forVotes + p.againstVotes >= quorum, "quorum not met");
    require(p.forVotes > p.againstVotes, "proposal rejected");

    p.executed = true;

    // [FIX C-01] Hardcode {value: 0} here even though propose()
    //   already requires value == 0. Defense-in-depth: ...
    (bool success, ) = p.target.call{value: 0}(p.data);
    require(success, "execution failed");

    emit ProposalExecuted(id);
}
```

**PoC:** See `test/C01_Fix_Verify.t.sol` --- four tests passing,
including `test_C01_ExecuteAlwaysZeroValue`, which verifies the
defense-in-depth measure.

**Recommendation:** Implement three architectural changes: (1) Whitelist
`target` in `execute()` using a Compound Governor or OpenZeppelin
Governor pattern, with a `proposalTarget` mapping that permits only
approved targets. (2) Use block snapshots for voting, either through
OpenZeppelin's `ERC20Votes` or manual snapshots taken in `propose()` so
voting power is fixed when the proposal is created. (3) Add an on-chain
timelock (OpenZeppelin `TimelockController`, with a delay of at least 48
hours) between voting close and execution.

**Status:** PARTIAL_FIX\
**Final Severity:** Critical\
**Confidence:** High

------------------------------------------------------------------------

### R-01 \| High \| Business Logic \| `delegateVote()`

**Location:** `TreasuryDAO.sol`, approximately lines 137--162
(`delegateVote`).

**Description:** `delegateVote()` checks `hasVoted[id][delegatee]`
instead of checking the caller, allowing a single EOA to multiply its
voting power by delegating to multiple different addresses
(double-counting).

**Impact:** Before the fix, a voter holding 1,000 tokens could cast
votes many times over (direct vote plus N `delegateVote` calls to new
wallets), allowing the voter to dominate quorum and proposal outcomes.

**Code snippet (before fix):**

``` solidity
function delegateVote(uint256 id, address delegatee, bool support) external {
    require(delegatee != msg.sender, "delegatee == caller");
    Proposal storage p = proposals[id];
    require(p.startTime != 0, "proposal not found");
    require(!p.canceled, "canceled");
    require(
        block.timestamp <= p.startTime + VOTING_PERIOD,
        "voting closed"
    );
    // FIX R-01: require(!hasVoted[id][msg.sender], "caller already voted");  // <-- VULNERABLE BEFORE FIX
    require(!hasVoted[id][delegatee], "delegate already voted");

    uint256 weight = govToken.balanceOf(msg.sender);
    require(weight > 0, "no voting power");

    hasVoted[id][delegatee] = true;  // <-- VULNERABLE: flag set for delegatee, not caller

    if (support) {
        p.forVotes += weight;
    } else {
        p.againstVotes += weight;
    }

    emit Voted(id, delegatee, support, weight);
}
```

**Recommendation:** (Fixed) Check `hasVoted[id][msg.sender]` and set the
flag for `msg.sender`, not `delegatee`.

**Status:** FIXED\
**Final Severity:** High\
**Confidence:** High

------------------------------------------------------------------------

### R-02 \| High \| Business Logic / DoS \| `_totalSupplyApprox()`

**Location:** `TreasuryDAO.sol` --- `_totalSupplyApprox()` function.

**Description:** `_totalSupplyApprox()` used
`totalSupply() - balanceOf(address(this))`; when governance tokens
entered the treasury (through deposits/transfers), `balanceOf(this)`
increased and quorum inflated without limit, potentially causing
governance paralysis.

**Impact:** Before the fix, depositing governance tokens into the
treasury would monotonically increase the quorum. Over time, quorum
could exceed the circulating supply, preventing any proposal from being
executed (permanent governance DoS).

**Code snippet (before fix):**

``` solidity
function _totalSupplyApprox() internal view returns (uint256) {
    // OLD FORMULA - BUG
    return govToken.balanceOf(address(this)) + 1_000_000 ether;  // <-- VULNERABLE: hardcoded + balanceOf(this)
}
```

**Code snippet (after fix):**

``` solidity
function _totalSupplyApprox() internal view returns (uint256) {
    uint256 ts = govToken.totalSupply();
    uint256 locked = govToken.balanceOf(address(this));
    return ts >= locked ? ts - locked : 0;
}
```

**Recommendation:** (Fixed) Use
`totalSupply() - balanceOf(address(this))`.

**Status:** FIXED\
**Final Severity:** High\
**Confidence:** High

------------------------------------------------------------------------

### R-03b \| Medium \| Access Control / Process \| On-chain Timelock

**Location:** `TreasuryDAO.sol` --- the entire `execute()` function.

**Description:** There is no on-chain timelock between voting close and
execution. A code comment mentions a "gentlemen's agreement" of 24
hours, but this is an off-chain safeguard, not an on-chain control. Once
the voting period ends, `execute()` can be called immediately, with no
reaction window for the community or guardian.

**Impact:** A malicious proposal that legitimately passes by majority
can be executed immediately. The community and guardian multisig have no
opportunity to react, analyze, or veto through an on-chain mechanism.
Off-chain mitigations such as a "gentlemen's agreement" have no
technical enforcement on the blockchain.

**Recommendation:** Implement an on-chain timelock using OpenZeppelin
`TimelockController` with a minimum delay of 48 hours. Pattern:
`execute()` should call `TimelockController.schedule()` and then
`TimelockController.execute()` after the delay. Alternatively, use
OpenZeppelin Governor, which integrates a timelock by default.

**Status:** PROPOSED_NEW\
**Final Severity:** Medium\
**Confidence:** High

------------------------------------------------------------------------

### R-04 \| Medium \| DoS / Access Control \| `propose()`

**Location:** `TreasuryDAO.sol`, approximately line 84 (`propose`).

**Description:** `propose()` had no minimum-token requirement for
creating proposals, opening the door to proposal spam (governance DoS).

**Impact:** Before the fix, anyone (including an EOA with no tokens)
could create a proposal at the cost of gas alone. A one-hour per-address
cooldown was insufficient to prevent bot-driven spam using many wallets.
Potential impact included DoS against off-chain indexers (Tally,
Snapshot) and the governance UI.

**Code snippet (after fix):**

``` solidity
function propose(
    address target,
    uint256 value,
    bytes calldata data,
    string calldata description
) external returns (uint256) {
    require(
        govToken.balanceOf(msg.sender) >= MIN_PROPOSAL_TOKENS,  // <-- FIX R-04: minimum threshold
        "insufficient tokens to propose"
    );
    require(
        block.timestamp >= lastProposalTime[msg.sender] + 1 hours,
        "cooldown active"
    );
    require(value == 0, "non-zero value not allowed");
    // ...
}
```

**Recommendation:** (Fixed) A minimum threshold of 1,000 governance
tokens was added. Consider adjusting this value based on actual
tokenomics.

**Status:** FIXED\
**Final Severity:** Medium\
**Confidence:** Medium (AI-only finding; not detected by Slither/Aderyn
as a default pattern)

------------------------------------------------------------------------

### R-05 \| Medium \| Unchecked Return Value \| `withdrawTreasury()` / `emergencyWithdrawAll()`

**Location:** `TreasuryDAO.sol`, approximately lines 165--170 and
189--191.

**Description:** `withdrawTreasury()`, `emergencyWithdrawAll()`, and
`depositToken()` did not check the return value of ERC20 transfers,
creating a risk of silent failure with non-standard tokens.

**Impact:** A non-compliant ERC20 token (such as older USDT
implementations) that returns `false` when a transfer fails would not
cause a revert. The `TreasuryWithdrawn` event would still be emitted
even though the tokens had not moved. This creates a critical
inconsistency in the treasury audit trail.

**Code snippet (before fix):**

``` solidity
function withdrawTreasury(address token, address to, uint256 amount) external onlyAdmin {
    IERC20(token).transfer(to, amount);  // <-- VULNERABLE: return value discarded
    emit TreasuryWithdrawn(token, to, amount);
}
```

**Recommendation:** (Fixed through R-05b) Use
`_safeTransfer()`/`_safeTransferFrom()` helpers with low-level calls and
three-layer validation (call success, return-data length, and decoded
boolean).

**Status:** FIXED\
**Final Severity:** Medium\
**Confidence:** High (detected by Slither: `unchecked-transfer`)

------------------------------------------------------------------------

### R-05b \| Medium \| Fix Implementation \| Safe Transfer Helpers

**Location:** `TreasuryDAO.sol` --- `_safeTransfer()` /
`_safeTransferFrom()` functions.

**Description:** Remediation for R-05: replace manual transfers with
safe transfer helpers to ensure that transfers either succeed or revert.

**Impact:** All asset-transfer paths (deposit, treasury withdrawal, and
emergency withdrawal) are now consistently safe for compliant and
non-compliant tokens. Tests show that a token returning `false` causes
an explicit revert with the message `"token transfer failed"`.

**Recommendation:** Keep the current implementation. For the next audit,
consider migrating to OpenZeppelin's `SafeERC20` library for
standardization and a broader audit history.

**Status:** FIXED\
**Final Severity:** Medium\
**Confidence:** High

------------------------------------------------------------------------

### R-06 \| Medium \| Missing Zero Check \| `constructor()`

**Location:** `TreasuryDAO.sol` --- `constructor()`.

**Description:** The constructor did not check whether
`admin != address(0)`, creating a risk that the admin could accidentally
be set to the zero address and permanently lock the contract.

**Impact:** Deployment with `_admin = address(0)` would permanently lock
all `onlyAdmin` functions, including `changeAdmin` itself. There would
be no on-chain recovery mechanism.

**Code snippet (after fix):**

``` solidity
constructor(address _govToken, address _admin) {
    require(_admin != address(0), "zero admin");  // <-- FIX R-06
    govToken = IERC20(_govToken);
    admin = _admin;
}
```

**Recommendation:** (Fixed) Also consider validating that
`IERC20.totalSupply()` exists in the constructor to ensure that
`govToken` is ERC20-compliant and avoid silent reverts during
`execute()`.

**Status:** FIXED\
**Final Severity:** Medium\
**Confidence:** High (detected by Slither: `missing-zero-check`)

------------------------------------------------------------------------

### B3 \| Low \| Event Emission \| `delegateVote()`

**Location:** `TreasuryDAO.sol`, approximately line 185.

**Description:** `delegateVote()` in `TreasuryDAO.sol` at line 185 emits
the event `Voted(id, delegatee, support, weight)`, recording the
delegatee as the voter, even though the actual caller who cast the vote
(and whose address is recorded in the `hasVoted` mapping) is
`msg.sender`. This is a breaking change for any indexer or subgraph that
queries "who voted for what" from events.

**Impact:** Inconsistency between event data and stored state. Off-chain
indexers that rely on events to track voters will report incorrect data.
This is not a direct security vulnerability, but it can corrupt
analytics and the audit trail.

**Recommendation:** Choose one of the following: (1) Emit
`Voted(id, msg.sender, support, weight)` for consistency with `vote()`.
(2) Add an `address indexed delegator` field and emit
`VoteDelegated(id, delegator, delegatee, support, weight)`. (3) Rename
the event to `VoteDelegated()` to make its semantics clear.

**Status:** CONFIRMED_STILL_PRESENT\
**Final Severity:** Low\
**Confidence:** High

------------------------------------------------------------------------

## 5. ARCHITECTURAL ROOT CAUSE

Three findings (C-01, R-01, and R-03b) share the same architectural root
cause: the contract uses a direct-execution governance design without
separating security concerns.

**Root cause:** `TreasuryDAO` combines three critical functions that
should be separated: (1) voting, (2) a proposal execution queue with a
delay, and (3) an execution-target whitelist. These concerns are
combined in a single contract with one `execute()` function that
performs an immediate arbitrary call. As a result, a weakness in one
concern (for example, the lack of snapshots) directly exposes another
concern (for example, arbitrary-call execution).

**Findings that are symptoms:** C-01 (combination of no timelock, no
whitelist, and no snapshots), R-01 (delegated voting without caller
validation, enabled by a `hasVoted[delegatee]` design separate from
`weight = balanceOf(msg.sender)`), and R-03b (no delay between voting
close and execution).

**Redesign recommendation:** Migrate to OpenZeppelin Governor +
OpenZeppelin TimelockController + ERC20Votes. This architecture
separates the three concerns: (a) ERC20Votes provides built-in snapshots
for voting power; (b) OpenZeppelin Governor manages the
proposal-vote-execution lifecycle with clearly defined quorum; (c)
OpenZeppelin TimelockController enforces a mandatory delay between
scheduling and execution; and (d) target whitelisting can be implemented
through a `proposalTargets` mapping or by restricting the Governor to
already-limited functions (transfers, minting, etc.). Reimplementation
using this pattern would address C-01, R-01, and R-03b together.

------------------------------------------------------------------------

## 6. GOVERNANCE/OPSEC FINDINGS

The Template B (governance/operational) audit was conducted on a limited
basis in a separate session. The findings are summarized below:

  ------------------------------------------------------------------------
  ID                      Severity                Brief Description
  ----------------------- ----------------------- ------------------------
  GOV-01                  Critical                Effective attack capital
                                                  is only \$372 (3,720 GOV
                                                  × \$0.1) to meet the
                                                  effective quorum based
                                                  on 10% historical
                                                  participation. Treasury
                                                  value at risk: \$25,000.
                                                  Cost-to-value ratio:
                                                  1.5%. On-chain timelock:
                                                  0 hours.

  GOV-03                  High                    `delegateVote` allows
                                                  double voting by the
                                                  same caller (same root
                                                  cause as R-01).

  GOV-04                  Medium                  `propose()` has no
                                                  minimum holding
                                                  requirement (same root
                                                  cause as R-04).

  OPSEC-01                Critical                `emergencyWithdrawAll`
                                                  allows an instant drain
                                                  of 100% of the treasury
                                                  without an on-chain
                                                  timelock. If three
                                                  multisig signers
                                                  mistakenly sign or are
                                                  affected by a UI
                                                  exploit, funds are lost
                                                  immediately with no
                                                  incident-response
                                                  window.

  OPSEC-02                High                    Arbitrary calls through
                                                  `execute()` combined
                                                  with low effective
                                                  quorum (\$372) make
                                                  governance attacks
                                                  highly feasible.

  OPSEC-03                Medium                  No pre-signing workflow
                                                  using
                                                  Tenderly/simulation.
                                                  Signers rely only on the
                                                  Ledger screen and
                                                  out-of-band
                                                  confirmation.

  OPSEC-04                Low                     No dedicated KMS for
                                                  backend/bot operations.
  ------------------------------------------------------------------------

Full details are available in the separate Template B reports
(GOV-SCOPE, GOV-AUDIT, OPSEC-SCOPE, and OPSEC-AUDIT).

------------------------------------------------------------------------

## 7. REMEDIATION STATUS SUMMARY

  -------------------------------------------------------------------------------------------------------------------------------------------------
  ID         Initial    Status                    Final      Verification                          Invariant Status                Residual Risk
             Severity                             Severity                                                                         
  ---------- ---------- ------------------------- ---------- ------------------------------------- ------------------------------- ----------------
  C-01       Critical   PARTIAL_FIX               Critical   PoC PASS for `{value: 0}`             INV-1, INV-2 PASS (with         Target
                                                                                                   `FAIL_KNOWN_LIMITATION` on      whitelist,
                                                                                                   `quorumReachable`)              voting
                                                                                                                                   snapshots, and
                                                                                                                                   on-chain
                                                                                                                                   timelock not yet
                                                                                                                                   implemented

  R-01       High       FIXED                     High       PoC shows double-counting is no       `invariant_singleVotingPower`   Flash-loan
                                                             longer possible                       PASS                            governance
                                                                                                                                   attack remains
                                                                                                                                   possible without
                                                                                                                                   snapshots

  R-02       High       FIXED                     High       New formula is proportional to        `invariant_quorumReachable`     Monitoring
                                                             circulating supply                    FAIL_KNOWN_LIMITATION (design,  needed if
                                                                                                   not a vulnerability)            govToken is
                                                                                                                                   designed with
                                                                                                                                   permissionless
                                                                                                                                   minting

  R-03b      Medium     PROPOSED_NEW              Medium     Not yet implemented                   ---                             Risk of
                                                                                                                                   immediate
                                                                                                                                   execution
                                                                                                                                   without a
                                                                                                                                   reaction window

  R-04       Medium     FIXED                     Medium     Six Foundry test cases PASS           ---                             1,000-token
                                                                                                                                   threshold is a
                                                                                                                                   placeholder;
                                                                                                                                   tune according
                                                                                                                                   to tokenomics

  R-05       Medium     FIXED                     Medium     PoC shows silent-failure token        ---                             ---
                                                             transfers revert                                                      

  R-05b      Medium     FIXED                     Medium     `_safeTransfer`/`_safeTransferFrom`   ---                             Consider
                                                             helpers tested                                                        migration to
                                                                                                                                   OpenZeppelin
                                                                                                                                   SafeERC20

  R-06       Medium     FIXED                     Medium     Constructor rejects `address(0)`      `invariant_adminNeverZero` PASS ---

  B3         Low        CONFIRMED_STILL_PRESENT   Low        Confirmed via grep at line 185        ---                             Event/state
                                                                                                                                   inconsistency
                                                                                                                                   for off-chain
                                                                                                                                   indexers
  -------------------------------------------------------------------------------------------------------------------------------------------------

------------------------------------------------------------------------

## 8. DISCLAIMER

This audit is a point-in-time review of the supplied version of the
TreasuryDAO code. "No findings" does not mean the code is bug-free; it
means that no vulnerabilities were identified within the audited scope
and based on the information available at the time.

Some findings (particularly those involving business logic and
interaction composition) were produced through AI-assisted reasoning and
may require further validation by a human auditor or other automated
tools. The confidence level in each finding indicates the auditor's
degree of confidence in its validity.

Recommendations:

-   Conduct a re-audit whenever significant code changes are made,
    especially to governance and treasury logic.
-   Keep invariant testing in the CI/CD pipeline to detect regressions
    early.
-   Consider conducting an operational security and governance audit in
    parallel, because approximately 72--76% of crypto losses in
    2025--2026 originated from off-chain domains.
-   Before accepting substantial real funds, implement all three
    architectural mitigations for C-01: target whitelisting, voting
    snapshots, and an on-chain timelock.

This report does not replace an in-depth manual review or automated
tools (static analysis/fuzzing). Independent verification of all
recommendations is advised before implementation.

------------------------------------------------------------------------

David Ray\
Smart Contract Security Auditor\
Review Date: 25 August 2026\
Contact: halocom74@gmail.com

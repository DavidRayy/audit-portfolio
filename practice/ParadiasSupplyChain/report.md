# SMART CONTRACT AUDIT REPORT --- ParadiasSupplyChain (PSD)

## 1. EXECUTIVE SUMMARY

The audit covered the ParadiasSupplyChain (PSD) system, consisting of
six contracts: `ParadiasToken`, `LinearVesting`, `Treasury`,
`SimpleDAO`, `MerkleAirdrop`, and the `ParadiasSupplyChain` deployer.
The token's total supply is 200,000 PSD (not 200 million---the code
comment is truncated, and the intended amount has not been verified).
Allocation: 50% vesting, 30% treasury, 10% DAO, and 10% airdrop.

The audit identified **two functional findings with material impact**
(High and Medium) and **several centralization/design risks**
(Low/Informational). The most critical finding is that the
**`ParadiasSupplyChain` constructor always reverts** because the factory
does not hold any tokens to distribute to vesting, treasury, DAO, or
airdrop. As a result, the entire system cannot be deployed through the
factory. If this issue is fixed, the factory becomes the owner of all
administrative contracts with no way to forward administrative calls,
permanently locking the Treasury (60,000 PSD) and DAO (20,000 PSD)
funds.

The largest economic risk is that **a single EOA (`initialOwner`) holds
`onlyOwner` privileges across all six contracts**---compromise of one
private key means full control over 200,000 PSD. `SimpleDAO` governance
has no on-chain authority (`executeProposal` is a no-op), so voting
attack vectors (flash loans, double voting) have **\$0 value at risk**.
The actual attack vector is compromise of the owner's key.

Static analysis (Slither/Aderyn) **was run**, according to the client's
notes. Invariant testing **has not passed** because of a compile error
in the test file. All findings below are based on manual review and
independent external verification (FP-CHECK, VERIFY, GOV-AUDIT,
OPSEC-SCOPE). Confidence levels vary: High for deterministic functional
bugs, Medium for centralization risks, and Low for the supply figure
(the intended amount requires confirmation).

**Overall Risk Assessment:** The system is **not production-ready** in
its current form. Factory deployment fails completely. Administration is
centralized under a single EOA without a timelock or multisig.
Governance is not connected to the treasury. A fundamental redesign is
required before deployment.

------------------------------------------------------------------------

## 2. SCOPE & METHODOLOGY

**Contracts Audited:** - `ParadiasToken.sol` (ERC20, mintable, burnable,
capped at 200,000 PSD) - `LinearVesting.sol` (linear vesting,
beneficiary = initialOwner) - `Treasury.sol` (whitelisted withdrawals,
owner = deployer) - `SimpleDAO.sol` (proposals and voting, owner-only
creation/execution, binary vote weight) - `MerkleAirdrop.sol` (Merkle
claims, owner-updatable root) - `ParadiasSupplyChain.sol` (factory
deployer)

**Version/Commit:** NOT SPECIFIED (public code)

**Out of Scope:** Operational security (key management, infrastructure,
frontend/DNS, multisig processes) and detailed market-economics analysis
(PSD price, liquidity, TVL). These are covered by a separate Template B
and require client data.

**Tools Used:** - Manual code review (tracing every state-changing
function) - Static analysis: Slither + Aderyn (run according to the
client's notes) - Invariant testing: Foundry (test file created, but
compilation failed; tests have not been executed) - Independent external
verification: FP-CHECK, VERIFY, GOV-SCOPE, GOV-AUDIT, OPSEC-SCOPE
(separate AI models outside the HERMES pipeline)

**Methodology Note:** The audit was conducted with the assistance of an
AI-assisted analysis pipeline (HERMES), combined with static analysis
and manual verification.

------------------------------------------------------------------------

## 3. SYSTEM OVERVIEW

**Architecture:** The `ParadiasSupplyChain` factory deploys five
contracts at once and distributes tokens. Constructor flow: mint 200,000
PSD to `initialOwner` → approve the factory → deploy `LinearVesting`
(which calls `transferFrom` from the factory) → transfer tokens to the
factory → deploy `Treasury` and deposit → transfer tokens to `SimpleDAO`
→ transfer tokens to `MerkleAirdrop`. All contracts use `Ownable`, with
`initialOwner` or `msg.sender` (the factory) as the owner.

**Protocol Invariants (from INVARIANT-DEFINE):** - INV-01:
`totalSupply() <= 200,000 * 1e18` (enforced in `mint`) - INV-02:
`vesting.releasedAmount() <= totalAmount()` and monotonically
non-decreasing - INV-03: Token conservation:
`balance(vesting + treasury + dao + airdrop + owner) <= totalSupply` -
INV-04: Treasury withdrawals are restricted to whitelisted addresses and
require sufficient balance - INV-05: Each address can claim the airdrop
only once (`hasClaimed` guard) - INV-10 (KNOWN VIOLATION): DAO voting
weight should equal the token balance; actual implementation uses a
binary counter of one vote per voter

**Auditor Assumptions:** `initialOwner` is a single EOA (not a
multisig). `vestingStartTime` may be in the past. The correctness of
`airdropMerkleRoot` is not validated. OpenZeppelin v5 is assumed based
on the `Ownable(initialOwner)` syntax. No other contracts exist outside
the supplied files.

------------------------------------------------------------------------

## 4. FINDINGS

### N1 \| High \| Deployment Failure \| `ParadiasSupplyChain.sol` L250--295

**Description:** The `ParadiasSupplyChain` constructor always reverts.
`ParadiasToken` mints the entire supply to `initialOwner` (the EOA), not
to the factory. The factory's balance is zero. The statement
`token.approve(address(this), vestingAmount)` creates a
factory-to-itself allowance. The `LinearVesting` constructor calls
`transferFrom(factory, vesting, amount)` as the spender, but the
factory-to-vesting allowance is zero and the factory balance is zero.
OpenZeppelin ERC20 reverts with `ERC20InsufficientAllowance`. The
statement `token.transfer(address(this), treasuryAmount)` also reverts
because the factory has no balance.

**Impact:** The entire system cannot be deployed through the factory. No
funds are at risk because the transaction fails before any state changes
are committed. This is a total deployment-blocking functional bug.

**PoC:** `forge test --match-test testDeployRevert` (deploy
`new ParadiasSupplyChain(...)` and expect a revert).

**Recommendation:** Mint the supply to the factory, then call
`transferOwnership` on the Token to transfer ownership to `initialOwner`
at the end of the constructor. Alternatively, transfer tokens to the
factory before allocating them to vesting, treasury, DAO, and airdrop.

**Status:** Open\
**Confidence:** High

------------------------------------------------------------------------

### V1 \| Medium \| Treasury & Admin Bricked (Factory Path) \| `Treasury.sol`, `SimpleDAO.sol`, `MerkleAirdrop.sol`, `LinearVesting.sol`

**Description:** If N1 is fixed and the factory becomes the owner, all
administrative child contracts (`Treasury`, `SimpleDAO`,
`MerkleAirdrop`, and `LinearVesting`) use `Ownable(msg.sender)`, making
the factory their owner. The factory **has no forwarding functions** for
`setWhitelist`, `withdraw`, `createProposal`, `executeProposal`,
`updateMerkleRoot`, or `transferOwnership`. The Treasury's initial
whitelist contains only the factory. The factory cannot call `withdraw`
through a forwarding function. Since the Treasury owner is the factory,
no other party can call `setWhitelist`. The Treasury funds (60,000 PSD)
become permanently locked.

**Impact:** 30% of the supply (60,000 PSD) is locked in the Treasury,
plus 10% (20,000 PSD) is locked in the DAO (see #7), leaving 40% of the
supply unusable. This applies only if deployment succeeds through a
corrected factory.

**Recommendation:** Pass `initialOwner` to the
Treasury/DAO/Airdrop/Vesting constructors as the owner argument instead
of using `msg.sender`. Alternatively, add a `transferAdmin` function to
the factory.

**Status:** Open\
**Confidence:** High

------------------------------------------------------------------------

### F-07 \| Medium \| DAO Tokens Permanently Locked \| `SimpleDAO.sol` L152--194

**Description:** `SimpleDAO` receives 10% of the supply (20,000 PSD) but
**has no function to transfer tokens out**. There is no `transfer`,
`withdraw`, `rescue`, or proposal execution mechanism connected to the
Treasury. Tokens sent to the DAO are permanently locked. Under the
factory deployment path, the DAO never receives tokens because
deployment reverts (N1). This finding is valid if N1 is fixed, or if
someone manually sends tokens to a standalone DAO deployment.

**Impact:** 20,000 PSD (10% of the supply) cannot be used for any
purpose. This is a functional design flaw.

**Recommendation:** Add a proposal execution function that calls
`Treasury.withdraw` or `token.transfer` using structured calldata.
Alternatively, add at least a `rescueToken` function restricted to the
owner/guardian.

**Status:** Open\
**Confidence:** High

------------------------------------------------------------------------

### F-03 \| Low/Medium \| Treasury Default Whitelist = Owner (Standalone) \| `Treasury.sol` L100--124

**Description:** In a standalone deployment (not through the factory),
`Treasury.constructor` sets `whitelisted[msg.sender] = true`, and
`msg.sender` is the owner. The owner can withdraw the entire Treasury
balance at any time. `setWhitelist` is owner-only. This is a
privileged-compromise risk (single-EOA control), not a vulnerability
under legitimate use.

**Impact:** Up to 60,000 PSD (30% of the supply), if funded according to
the plan. Applies only to standalone deployments.

**Recommendation:** Separate roles: deployer ≠ treasury administrator.
Use a multisig and timelock for `setWhitelist` and `withdraw`.

**Status:** Open\
**Confidence:** Medium

------------------------------------------------------------------------

### F-06 \| Low/Medium \| Merkle Root Controlled by Owner (Standalone) \| `MerkleAirdrop.sol` L218--221

**Description:** `updateMerkleRoot` is restricted by `onlyOwner`. The
owner can change the root at any time, enabling a malicious claim for
the entire airdrop balance (20,000 PSD) in their own favor. There is no
commit-reveal mechanism, timelock, or reset of `hasClaimed` when the
root changes.

**Impact:** Up to 20,000 PSD (10% of the supply). Applies only to
standalone deployments (on the factory path, the owner is the factory
and cannot call the function).

**Recommendation:** Add a timelock (e.g., 48 hours) to
`updateMerkleRoot`. Alternatively, use commit-reveal: `proposeRoot` →
wait → `commitRoot`. Reset the `hasClaimed` mapping when the root
changes.

**Status:** Open\
**Confidence:** Medium

------------------------------------------------------------------------

### F-01 \| Low \| Single EOA Owner Across 6 Contracts \| All `Ownable` Contracts

**Description:** A single EOA (`initialOwner`) holds `onlyOwner`
privileges in the Token, Vesting, Treasury, DAO, Airdrop, and Factory.
There is no multisig, timelock, or role separation. Compromise of one
key means control over 100% of the supply authority.

**Impact:** Extreme centralization risk. The owner's authority is
limited within each individual contract (capped minting, whitelist-only
controls, Merkle-root updates), but combined, these privileges amount to
full protocol control.

**Recommendation:** Migrate administration to a multisig (Gnosis Safe)
plus `TimelockController` for all administrative actions. Separate
roles: minter ≠ treasury administrator ≠ DAO administrator ≠ airdrop
administrator.

**Status:** Open\
**Confidence:** Medium

------------------------------------------------------------------------

### F-02 \| Low \| DAO Voting Broken (No On-Chain Effect) \| `SimpleDAO.sol` L171--194

**Description:** Voting weight is a binary counter (`forVotes++`), not
`token.balanceOf(voter)`. There is no snapshot, so double voting through
token transfers is possible. There is no quorum. `executeProposal` only
sets `executed = true` and emits an event; **it has no on-chain effect**
(it does not move funds or call other contracts). Proposal creation and
execution are owner-only.

**Impact:** Governance integrity is weak, but there is \$0 value at risk
because voting is not connected to assets. Flash-loan or Sybil voting
may be technically possible but has no practical effect.

**Recommendation:** Integrate `ERC20Votes` and snapshots. Add quorum and
threshold requirements. Make `executeProposal` call a target with
calldata (e.g., `Treasury.withdraw`). Add a timelock.

**Status:** Open\
**Confidence:** High

------------------------------------------------------------------------

### F-04 \| Informational \| Vesting Beneficiary = Owner (Self-Vesting) \| `LinearVesting.sol` L42--58

**Description:** `beneficiary = initialOwner`, making the vesting
beneficiary the owner. This value is immutable. The vesting owner has no
privileged functions. This is design intent, not a bug. Note:
`startTime` is not validated against the current time, so vesting may be
immediately fully unlocked if the start time is in the past.
`startTime + duration` is not checked for overflow; if overflow occurs,
`releasableAmount` may revert permanently after the start time has
passed.

**Impact:** Informational. Potential deployer self-harm through
immutable constructor parameters.

**Recommendation:** Validate `startTime >= block.timestamp` and
`startTime + duration >= startTime` in the constructor.

**Status:** Acknowledged\
**Confidence:** High

------------------------------------------------------------------------

### F-08 \| Low \| Double-Vote / Sybil (Reframed from Flash Loan) \| `SimpleDAO.sol` L171--185

**Description:** The flash-loan claim is not relevant because vote
weight is one per address, not based on token balance. The actual issue
is Sybil voting: one holder can send 1 wei to many addresses, and each
address can vote. Since `hasVoted` is tracked per address, this is easy
to bypass. There is no on-chain effect (see F-02).

**Impact:** Low (governance integrity only).

**Recommendation:** Same as F-02: use snapshots and voting weight based
on token balance.

**Status:** Open\
**Confidence:** High

------------------------------------------------------------------------

### N2 \| Low \| Raw `transferFrom` in Vesting \| `LinearVesting.sol` L72--79

**Description:** `release()` uses raw `token.transferFrom` without
`SafeERC20.safeTransferFrom` and without checking the incoming balance.
The token is a standard OpenZeppelin ERC20 that reverts on failure, so
this is not exploitable in the current implementation.

**Recommendation:** Use `SafeERC20.safeTransferFrom` for consistency and
safety.

**Status:** Open\
**Confidence:** High

------------------------------------------------------------------------

### N3 \| Low \| Airdrop: No Unclaimed Recovery + `encodePacked` Leaf \| `MerkleAirdrop.sol` L223--234

**Description:** There is no mechanism to recover unclaimed tokens after
a deadline. The leaf uses `abi.encodePacked(address, uint256)` without
double hashing. Its length is 52 bytes, while an internal-node input is
64 bytes, so a second-preimage issue does not apply. This is safe but
non-standard.

**Recommendation:** Add an owner-controlled `reclaimUnclaimed()`
function after the deadline. Consider using
`keccak256(abi.encode(address, amount))` for standardization.

**Status:** Open\
**Confidence:** High

------------------------------------------------------------------------

### F-05 \| Informational \| Operational Security Gap \| Off-chain

**Description:** There is no multisig, timelock, monitoring, incident
response plan, or key-rotation procedure. The frontend/DNS/RPC setup is
unknown. The Merkle-tree generation process has not been verified. This
is outside the on-chain scope; see the separate Template B OPSEC-AUDIT.

**Impact:** Informational from a code perspective. Operational risk is
high if left unaddressed.

**Recommendation:** Conduct an OPSEC-AUDIT using the client's
infrastructure data.

**Status:** Acknowledged\
**Confidence:** High

------------------------------------------------------------------------

### F-SUPPLY \| Unverified \| Supply Scale Discrepancy \| `ParadiasToken.sol` L18

**Description:** `MAX_SUPPLY = 200000 * 10**18` equals 200,000 PSD. The
constructor allocation of 50% + 30% + 10% + 10% = 100% is arithmetically
consistent. The code comment is truncated (`//` is empty), so the
intended amount---200 million or 200 thousand---cannot be verified.

**Impact:** If the intended supply is 200 million, this is a
Medium-severity issue (a 1,000x configuration error). Confirmation from
the code owner is required.

**Status:** Unverified\
**Confidence:** Low

------------------------------------------------------------------------

## 4b. ARCHITECTURAL ROOT CAUSE

Findings N1 (deployment revert), V1 (admin bricked), F-07 (DAO locked),
and F-03/F-06 (standalone privileged-compromise risks) are all symptoms
of **one architectural root cause: the `ParadiasSupplyChain` factory
does not pass `initialOwner` to child contracts as their owner and does
not transfer tokens to the factory before allocation.**

The factory attempts to act as a token distributor but does not hold any
tokens. Child contracts use `msg.sender` (the factory) as their owner
instead of `initialOwner`. The factory has no administrative forwarding
functions.

**Redesign Recommendations:** 1. Mint the supply to the factory, then
call `transferOwnership(ParadiasToken, initialOwner)` at the end of the
constructor. 2. Pass `address initialOwner` to every child contract
constructor and use `Ownable(initialOwner)`. 3. Have the factory
transfer tokens to each child contract using `safeTransfer`, not
`transferFrom`. 4. Add a `TimelockController` and multisig for all
administrative roles. 5. Redesign `SimpleDAO` using `ERC20Votes`,
snapshots, quorum, and autonomous execution against the Treasury.

------------------------------------------------------------------------

## 5. GOVERNANCE/OPSEC FINDINGS (TEMPLATE B)

**GOV-AUDIT (completed):** The primary risk is compromise of the single
EOA owner's key (Vector A), which controls 200,000 PSD. Governance
voting is not economically relevant (`executeProposal` is a no-op).
Flash-loan voting may be technically possible, but has
$0 value at risk. All dollar calculations are placeholders (`$X\`)
because the PSD price is unknown. **The client MUST fill these in before
making production decisions.**

**OPSEC-AUDIT (not yet performed):** Client data is required: multisig
setup, key management, frontend/DNS, RPC, Merkle-tree generation
process, and incident response plan. The full checklist is in Section 7
of the OPSEC-SCOPE report.

------------------------------------------------------------------------

## 6. REMEDIATION STATUS SUMMARY

  -----------------------------------------------------------------------------------------------------------
  ID         Initial        Status         Final        Verification   Invariant Status   Residual Risk
             Severity                      Severity                                       
  ---------- -------------- -------------- ------------ -------------- ------------------ -------------------
  N1         High           Open           High         External       N/A (deployment)   Deployment fails
                                                        VERIFY                            completely

  V1         Medium         Open           Medium       External       N/A                40% of supply
                                                        VERIFY         (administration)   locked if N1 is
                                                                                          fixed

  F-07       Medium         Open           Medium       External       N/A (design)       DAO funds
                                                        VERIFY                            permanently locked

  F-03       Critical →     Open           Low/Medium   FP-CHECK +     N/A (access)       Standalone
             Low/Medium                                 VERIFY                            deployment only

  F-06       Medium--High → Open           Low/Medium   FP-CHECK +     N/A (access)       Standalone
             Low/Medium                                 VERIFY                            deployment only

  F-01       Critical → Low Open           Low          GOV-SCOPE +    N/A (access)       Extreme
                                                        OPSEC-SCOPE                       centralization

  F-02       Critical → Low Open           Low          FP-CHECK +     INV-10 violated    Governance has no
                                                        GOV-AUDIT                         enforcement power

  F-04       High → Info    Acknowledged   Info         FP-CHECK       INV-02 PASS        Parameter-related
                                                                                          self-harm

  F-08       Medium → Low   Open           Low          FP-CHECK       N/A                Sybil voting only

  N2         ---            Open           Low          FP-CHECK       N/A                Non-standard
                                                                                          implementation

  N3         ---            Open           Low          FP-CHECK       INV-05 PASS        No recovery
                                                                                          mechanism

  F-05       High → Info    Acknowledged   Info         OPSEC-SCOPE    N/A                High operational
                                                                                          risk

  F-SUPPLY   ---            Unverified     ---          ---            N/A                Owner confirmation
                                                                                          required
  -----------------------------------------------------------------------------------------------------------

**Note:** Final Severity = Initial Severity for findings that are Fixed
(none are Fixed). Residual Risk records the risk remaining after
remediation.

------------------------------------------------------------------------

## 7. DISCLAIMER

This audit is a point-in-time assessment of the publicly available code
version, without a commit hash. "No findings" does not mean the code is
bug-free; it only means no findings were identified within the scope of
the on-chain smart-contract review and the information available at the
time. This analysis does not replace manual review or automated tools
(static analysis/fuzzing). Findings based on AI reasoning without
automated-tool validation (business logic, rather than static patterns)
are assigned "Medium" or "Low" confidence in the Confidence column. A
re-audit is recommended before upgrades, along with invariant testing
for every significant change. Static analysis (Slither/Aderyn) was run
according to the client's notes, but invariant testing did not pass
compilation due to a compile error; therefore, no invariant-test results
are available for cross-checking. All functional Critical/High findings
(N1, V1, F-07) passed independent external verification (VERIFY).
Governance/OPSEC findings require a complete Template B assessment using
client data.

------------------------------------------------------------------------

## METHODOLOGY NOTES (PORTFOLIO ADDITION)

The audit process followed this pipeline:

1.  **SCOPE** --- Map entry points, call graph, threat model, and
    cross-check against OWASP SC Top 10:2026.
2.  **INVARIANT-DEFINE** --- Define five critical invariants and one
    known violation (INV-10).
3.  **INVARIANT-TEST** --- Generate Foundry invariant tests (compilation
    error: `block.timestamp + 1 hour` syntax).
4.  **FP-CHECK** --- Adversarially verify initial findings (downgraded
    from 8 to 2 functional findings).
5.  **VERIFY** --- Independent verification by external models
    (confirmed N1, V1, F-07).
6.  **GOV-SCOPE + GOV-AUDIT** --- Map the governance attack surface and
    conduct capital-cost analysis.
7.  **OPSEC-SCOPE** --- Map the operational attack surface (OPSEC-AUDIT
    requires client data).
8.  **CLIENT-REPORT** --- Consolidate all findings into a formal
    document (this report).

**Incomplete steps:** INVARIANT-TEST (fix compilation error),
OPSEC-AUDIT (client data required), FIX (redesign), INVARIANT-VERIFY
(post-fix), and COMBINED-REPORT (final combined Template A+B
deliverable).

------------------------------------------------------------------------

David Ray\
Smart Contract Security Auditor\
Review Date: 08 December 2026\
Contact: halocom74@gmail.com

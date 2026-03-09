# Security Heuristic Audit: TrustBonding & ProgressiveCurve

**Auditor:** Agent 1  
**Date:** March 9, 2025  
**Scope:** TrustBonding.sol (lines 347-395, 470-606), ProgressiveCurve.sol (lines 56-159)

---

## CONTRACT 1: TrustBonding.sol

### TB-01: Missing Invariant Check — totalClaimedRewardsForEpoch Can Exceed Utilization-Adjusted Emissions

**Severity:** Low  
**Location:** `claimRewards` (lines 347-390), `_userEligibleRewardsForEpoch` (lines 364-379)

**Description:**  
The contract enforces `totalClaimedRewardsForEpoch[prevEpoch] += userRewards` without an explicit cap against `_emissionsForEpoch(prevEpoch)` (the system utilization-adjusted epoch emissions). The reclaim logic in `getUnclaimedRewardsForEpoch` uses `epochRewards = getEmissionsAtEpoch(epoch)` (max emissions), not utilization-adjusted emissions. Due to rounding and the pro-rata + personal utilization formula, the sum of all user claims should theoretically stay ≤ `_emissionsForEpoch(epoch)`. However, there is no on-chain assertion, and a subtle rounding bug could allow `totalClaimedRewardsForEpoch` to exceed the actual allocatable emissions for that epoch.

**Impact:**  
If rounding ever favored users, the SatelliteEmissionsController could mint/transfer more TRUST than was actually emitted for the epoch. Reclaim would still use max emissions, so the accounting mismatch could lead to protocol insolvency or incorrect reclaim amounts.

**Recommendation:**  
Add an invariant check before updating state:
```solidity
uint256 epochEmissions = _emissionsForEpoch(prevEpoch);
if (totalClaimedRewardsForEpoch[prevEpoch] + userRewards > epochEmissions) {
    userRewards = epochEmissions - totalClaimedRewardsForEpoch[prevEpoch];
}
```
Or revert if the invariant would be violated.

---

### TB-02: Recipient Manipulation — Claim to Contract Without Withdraw

**Severity:** Low  
**Location:** `claimRewards` (lines 347-390)

**Description:**  
`claimRewards(address recipient)` allows the caller to direct rewards to any non-zero address. If `recipient` is a contract that does not implement a withdrawal path for the received TRUST, rewards can be locked permanently. This is not a direct exploit but enables griefing (e.g., claiming to a burn address or a contract that traps funds).

**Impact:**  
Rewards can be intentionally or accidentally sent to an address that cannot use them, effectively burning or locking user rewards.

**Recommendation:**  
Document that `recipient` must be an EOA or a contract with a withdrawal mechanism. Consider adding a pull-based pattern (claim to self, then transfer) or validating that `recipient` is not a known non-withdrawable contract.

---

### TB-03: Division-by-Zero in _getNormalizedUtilizationRatio When utilizationTarget Is Zero

**Severity:** Low (mitigated)  
**Location:** `_getNormalizedUtilizationRatio` (lines 458-468), `_getPersonalUtilizationRatio` (lines 381-424), `_getSystemUtilizationRatio` (lines 426-456)

**Description:**  
`_getNormalizedUtilizationRatio(delta, target, lowerBound)` computes `utilizationRatio = lowerBound + (delta * ratioRange) / target`. If `target == 0`, this would divide by zero. In both personal and system paths, `target == 0` is handled before reaching this function: for personal, `userUtilizationTarget == 0` returns either 100% or `personalUtilizationLowerBound`; for system, `utilizationTarget == 0` implies `utilizationDelta >= utilizationTarget` (since delta > 0), so the function returns 100% and never calls `_getNormalizedUtilizationRatio`. The division-by-zero is therefore avoided.

**Impact:**  
None under current logic.

**Recommendation:**  
Add an explicit `require(target > 0)` in `_getNormalizedUtilizationRatio` as defense-in-depth.

---

### TB-04: Utilization Ratio Gaming — Strategic Non-Claim to Manipulate Next Epoch

**Severity:** Medium  
**Location:** `_getPersonalUtilizationRatio` (lines 381-424), `_getSystemUtilizationRatio` (lines 426-456)

**Description:**  
Personal utilization uses `userUtilizationTarget = userClaimedRewardsForEpoch[_account][_epoch - 1]`. If a user was eligible for rewards in epoch N but did not claim, `userUtilizationTarget == 0` and they receive `personalUtilizationLowerBound` (e.g., 25%) in epoch N+1. Conversely, claiming in epoch N sets a higher target and can yield up to 100% in epoch N+1 if utilization delta meets or exceeds the target. A user can game this by: (1) not claiming in a low-utilization epoch to avoid setting a low target, or (2) timing claims to maximize the ratio when utilization delta is favorable. The system utilization ratio similarly depends on `totalClaimedRewardsForEpoch[_epoch - 1]`, so if many users delay claiming, the system target stays low and the next epoch’s system ratio can be inflated.

**Impact:**  
Users can optimize reward extraction by strategically delaying claims. Protocol emissions may be skewed toward epochs where utilization appears higher due to delayed claiming.

**Recommendation:**  
Consider using a “virtual” or imputed claim amount for non-claimers (e.g., treat unclaimed eligible rewards as if claimed for target purposes) to reduce gaming. Document the economic design and expected behavior.

---

### TB-05: First-Claim Advantage in Epoch Boundary

**Severity:** Low  
**Location:** `claimRewards` (lines 347-390), `_userEligibleRewardsForEpoch` (lines 364-379)

**Description:**  
Rewards are computed from `userBondedBalanceAtEpochEnd(account, prevEpoch)` and `totalBondedBalanceAtEpochEnd(prevEpoch)`. All claimers in the same epoch receive the same pro-rata share of emissions. There is no explicit first-claim advantage in the math. However, the first claimer in an epoch updates `totalClaimedRewardsForEpoch` and `userClaimedRewardsForEpoch`, which affects utilization targets for the *next* epoch. Early claimers who also have high utilization delta can lock in a higher personal ratio for the following epoch before others claim.

**Impact:**  
Minor timing advantage; no direct theft of other users’ rewards.

**Recommendation:**  
Document epoch-boundary behavior. Consider snapshotting utilization targets at a fixed time to reduce timing sensitivity.

---

### TB-06: DoS / Grief — Pause Blocks Reclaim

**Severity:** Low  
**Location:** `claimRewards` (line 347), `whenNotPaused`

**Description:**  
`claimRewards` is protected by `whenNotPaused`. If the contract is paused, users cannot claim. Reclaim of unclaimed emissions is performed by the SatelliteEmissionsController via `withdrawUnclaimedEmissions` and `bridgeUnclaimedEmissions`, which do not call TrustBonding’s claim path. Reclaim uses `getUnclaimedRewardsForEpoch`, a view function, and does not require TrustBonding to be unpaused. Therefore, pausing does not block reclaim.

**Impact:**  
Pausing blocks user claims but not protocol reclaim. No additional DoS for reclaim.

**Recommendation:**  
None required; document that pause only affects user claims.

---

### TB-07: getUserUtilizationInEpoch Revert — Late Vault Joiners (Theoretical)

**Severity:** Low  
**Location:** `_getPersonalUtilizationRatio` (lines 509-510), `IMultiVault.getUserUtilizationInEpoch`

**Description:**  
`_getPersonalUtilizationRatio` calls `getUserUtilizationInEpoch(_account, _epoch - 1)` and `getUserUtilizationInEpoch(_account, _epoch)`. `getUserUtilizationInEpoch` reverts with `MultiVault_EpochNotTracked` when the user has no tracked epoch strictly before the requested epoch (i.e., all of `userEpochHistory[0,1,2]` are greater than the requested epoch). For `claimRewards`, we only ever query `prevEpoch` and `prevEpoch - 1`, which are recent. A user would need to have vault activity only in epochs strictly after `prevEpoch` to trigger a revert. At claim time for epoch N, `prevEpoch = N - 1`, so we need history for N-2 and N-1. A user’s history cannot include epochs beyond the current epoch, so at claim time the latest possible history is `prevEpoch`. The revert condition appears unreachable for the normal claim flow.

**Impact:**  
Theoretical; current flow likely does not hit this revert.

**Recommendation:**  
Add integration tests for users who lock TRUST early but only interact with the vault in later epochs. If a revert path exists, add a fallback (e.g., use `personalUtilizationLowerBound` when `getUserUtilizationInEpoch` would revert).

---

## CONTRACT 2: ProgressiveCurve.sol

### PC-01: Slope Validation — slope18 % 2 != 0 Rejects Valid Slopes

**Severity:** Low  
**Location:** `initialize` (line 60)

**Description:**  
The check `slope18 % 2 != 0` rejects any odd slope (e.g., 1e18, 3e18). This ensures `HALF_SLOPE = slope18 / 2` is exact in integer math. Odd slopes would lose precision (e.g., 3e18/2 = 1e18). The restriction is intentional to avoid precision loss but limits deployable curve configurations.

**Impact:**  
Operators cannot use odd slopes; no security vulnerability, but reduced flexibility.

**Recommendation:**  
Document that slope must be even. If odd slopes are desired, use a different scaling (e.g., store slope with extra precision and adjust formulas).

---

### PC-02: MAX_SHARES / MAX_ASSETS Overflow in initialize

**Severity:** Low (mitigated)  
**Location:** `initialize` (lines 65-69)

**Description:**  
`MAX_SHARES = unwrap(sqrt(wrap(uMAX_UD60x18 / uUNIT)))` and `MAX_ASSETS = unwrap(mul(PCMath.square(maxSharesUD), HALF_SLOPE))`. The sqrt and square are chosen to stay within UD60x18 range. `uMAX_UD60x18` is ~1.15e77; `uMAX_UD60x18 / uUNIT` is ~1.15e59; sqrt gives ~3.4e29. Squaring and multiplying by HALF_SLOPE (≤ 1e18) keeps the result within bounds. No overflow observed for typical slopes.

**Impact:**  
None for standard parameters.

**Recommendation:**  
Add unit tests with maximum slope values to verify no overflow. Consider explicit overflow checks if slope can be configured very high.

---

### PC-03: previewMint Rounding — mulUp and squareUp Favor Protocol

**Severity:** Informational  
**Location:** `previewMint` (lines 128-134)

**Description:**  
`area = sub(PCMath.squareUp(sNext), PCMath.square(s))` and `assetsUD = PCMath.mulUp(area, HALF_SLOPE)`. Using `squareUp` for `sNext` and `mulUp` for the final assets rounds up the required assets. This favors the protocol (users pay more to mint) and is the correct direction for ERC-4626-style “round up for mint” semantics.

**Impact:**  
No exploit; rounding is conservative for the protocol.

**Recommendation:**  
None; document rounding direction for auditors.

---

### PC-04: previewWithdraw Rounding and Underflow (Known)

**Severity:** Medium (known)  
**Location:** `previewWithdraw` (lines 148-158)

**Description:**  
`inner = sub(PCMath.square(s), deduct)` where `deduct = PCMath.divUp(wrap(assets), HALF_SLOPE)`. When `totalAssets` exceeds the curve-consistent value (e.g., due to donations), `deduct` can exceed `square(s)`, causing `sub` to underflow and revert. This is a known issue (see `ProgressiveCurve_PreviewWithdrawUnderflow.t.sol`).

**Impact:**  
Users cannot withdraw when the vault holds more assets than the curve formula (e.g., after donations). Withdrawals revert.

**Recommendation:**  
Clamp `deduct` to `square(s)` or use a hybrid formula that handles donation scenarios. Consider a separate path for “excess assets” when totalAssets > curve formula.

---

### PC-05: totalShares = 0, totalAssets = 0 — First Deposit

**Severity:** Low  
**Location:** `previewMint` (lines 125-135), `_convertToShares` (lines 213-221)

**Description:**  
When `totalShares = 0` and `totalAssets = 0`, `previewMint(shares, 0, 0)` computes `area = squareUp(shares) - square(0) = squareUp(shares)` and `assets = mulUp(area, HALF_SLOPE)`. This matches the integral of the progressive curve from 0 to shares: `(1/2) * slope * shares^2`. The first depositor pays the correct cost. `_convertToShares` for the first deposit uses `inner = add(square(0), div(assets, HALF_SLOPE)) = assets / HALF_SLOPE` and `shares = sqrt(inner) - 0 = sqrt(2*assets/slope)`, which is the inverse. No manipulation identified for the first deposit.

**Impact:**  
First deposit math is correct; no inflation attack from a malicious first depositor.

**Recommendation:**  
Add explicit tests for `(0,0)` and minimal first-deposit amounts to lock in expected behavior.

---

### PC-06: Curve Formula — area = (sNext² - s²) * HALF_SLOPE

**Severity:** Informational  
**Location:** `previewMint` (lines 130-132), `_convertToAssets` (lines 239-241)

**Description:**  
For a linear price curve `p(s) = slope * s`, the cost to mint from `s` to `sNext` is the integral `∫ slope * s ds = (slope/2) * (sNext² - s²)`. The implementation uses `area = sNext² - s²` and `assets = area * HALF_SLOPE`, which is correct. The formula is consistent for both mint and redeem.

**Impact:**  
No mathematical error.

**Recommendation:**  
None.

---

### PC-07: previewWithdraw sqrt(inner) — No Underflow Before sqrt

**Severity:** Low (mitigated)  
**Location:** `previewWithdraw` (lines 154-156)

**Description:**  
`inner = sub(PCMath.square(s), deduct)`. If `deduct > square(s)`, `sub` reverts before `sqrt(inner)` is called. The underflow is in `sub`, not in `sqrt`. For valid inputs where `assets <= totalAssets` and the vault is curve-consistent, `deduct <= square(s)` and `inner >= 0`. The known failure mode is when totalAssets exceeds the curve (donation), as in PC-04.

**Impact:**  
Same as PC-04; no additional underflow in sqrt.

**Recommendation:**  
See PC-04.

---

### PC-08: Asymmetric Rounding Between previewMint and previewDeposit

**Severity:** Low  
**Location:** `previewMint` (lines 130-132), `_convertToShares` (lines 216-218)

**Description:**  
`previewMint` uses `squareUp(sNext)` and `mulUp` (round up). `_convertToShares` (previewDeposit) uses `square(s)` (round down) and `div` (round down). For a given share amount, `previewMint` returns the ceiling of required assets; for a given asset amount, `previewDeposit` returns the floor of shares. This asymmetry is standard for ERC-4626 (round up for assets in, round down for shares out) and protects the vault from share inflation.

**Impact:**  
No exploit; design is sound.

**Recommendation:**  
Document the rounding scheme in NatSpec.

---

### PC-09: currentPrice Ignores totalAssets

**Severity:** Informational  
**Location:** `currentPrice` (lines 188-196)

**Description:**  
`currentPrice(totalShares, totalAssets)` returns `totalShares * SLOPE` and does not use `totalAssets`. For a progressive curve, price depends only on share supply. The parameter is present for interface compatibility. No security impact.

**Impact:**  
None.

**Recommendation:**  
None.

---

## Summary

| ID   | Severity  | Contract       | Title                                              |
|------|-----------|----------------|----------------------------------------------------|
| TB-01| Low       | TrustBonding   | Missing invariant check on totalClaimedRewardsForEpoch |
| TB-02| Low       | TrustBonding   | Recipient manipulation / griefing                  |
| TB-03| Low       | TrustBonding   | Division-by-zero (mitigated)                       |
| TB-04| Medium    | TrustBonding   | Utilization ratio gaming via strategic non-claim   |
| TB-05| Low       | TrustBonding   | First-claim advantage (minor)                      |
| TB-06| Low       | TrustBonding   | DoS / pause (reclaim not blocked)                 |
| TB-07| Low       | TrustBonding   | getUserUtilizationInEpoch revert (theoretical)     |
| PC-01| Low       | ProgressiveCurve | Slope validation restricts odd slopes            |
| PC-02| Low       | ProgressiveCurve | MAX_SHARES/MAX_ASSETS overflow (mitigated)       |
| PC-03| Info      | ProgressiveCurve | previewMint rounding direction                    |
| PC-04| Medium    | ProgressiveCurve | previewWithdraw underflow (known)                 |
| PC-05| Low       | ProgressiveCurve | First deposit (0,0) handling                       |
| PC-06| Info      | ProgressiveCurve | Curve formula correctness                         |
| PC-07| Low       | ProgressiveCurve | sqrt(inner) underflow (mitigated)                 |
| PC-08| Low       | ProgressiveCurve | Asymmetric rounding                              |
| PC-09| Info      | ProgressiveCurve | currentPrice ignores totalAssets                  |

# Consolidated Heuristic Security Audit: Intuition Protocol

**Scope**: TrustBonding, ProgressiveCurve, OffsetProgressiveCurve, AtomWallet, TrustSwapAndBridgeRouter, BaseCurve  
**Date**: March 9, 2025  
**Method**: 3 subagents, 2 contracts each, line-by-line heuristic analysis

---

## Executive Summary

| Severity | Count |
|----------|-------|
| Medium   | 6     |
| Low      | 14    |
| Info     | 15    |

**Key Medium Findings**:
1. **TrustBonding**: Utilization ratio gaming via strategic non-claim (TB-04)
2. **ProgressiveCurve**: previewWithdraw underflow on donations (PC-04)
3. **OffsetProgressiveCurve**: OFFSET underflow in initialize when too large
4. **TrustSwapAndBridgeRouter**: Bridge fee quoted for minTrustOut but bridge uses amountOut (H-01)
5. **BaseCurve**: Missing __gap for upgrade safety (H-11)

---

## 1. TrustBonding.sol

| ID    | Sev  | Title |
|-------|------|-------|
| TB-01 | Low  | Missing invariant check on totalClaimedRewardsForEpoch |
| TB-02 | Low  | Recipient manipulation / griefing (claim to trap contract) |
| TB-03 | Low  | Division-by-zero in _getNormalizedUtilizationRatio (mitigated) |
| **TB-04** | **Medium** | **Utilization ratio gaming via strategic non-claim** |
| TB-05 | Low  | First-claim advantage (minor) |
| TB-06 | Low  | Pause blocks claims (reclaim not blocked) |
| TB-07 | Low  | getUserUtilizationInEpoch revert (theoretical) |

**TB-04 Detail**: Personal utilization uses `userClaimedRewardsForEpoch[_epoch-1]` as target. Users can delay claims to avoid setting a low target, or time claims to maximize ratio when utilization delta is favorable. System ratio similarly affected by delayed claiming.

---

## 2. ProgressiveCurve.sol

| ID    | Sev  | Title |
|-------|------|-------|
| PC-01 | Low  | Slope validation restricts odd slopes |
| PC-02 | Low  | MAX_SHARES/MAX_ASSETS overflow (mitigated) |
| PC-03 | Info | previewMint rounding direction |
| **PC-04** | **Medium** | **previewWithdraw underflow on donations** |
| PC-05 | Low  | First deposit (0,0) handling |
| PC-06 | Info | Curve formula correctness |
| PC-07 | Low  | sqrt(inner) underflow (mitigated) |
| PC-08 | Low  | Asymmetric rounding |
| PC-09 | Info | currentPrice ignores totalAssets |

**PC-04 Detail**: When totalAssets exceeds curve-consistent value (donations), `inner = s² - deduct` underflows. Withdrawals revert.

---

## 3. OffsetProgressiveCurve.sol

| ID   | Sev  | Title |
|------|------|-------|
| **1** | **Medium** | **OFFSET underflow in initialize when offset18 >= sqrt(max)** |
| 2   | Low  | previewWithdraw inner underflow with skewed state |
| 3   | Info | Overflow analysis — no issue under valid inputs |
| 4   | Info | Offset vs ProgressiveCurve comparison |

**Finding 1 Detail**: `maxSharesUD = sqrt(uMAX_UD60x18/uUNIT) - OFFSET`. No upper-bound check on offset; if offset >= ~3.4e29, sub() underflows.

---

## 4. AtomWallet.sol

| ID  | Sev  | Title |
|-----|------|-------|
| 5   | Info | execute/executeBatch — no protocol drain |
| 6   | Low  | executeBatch DoS if dest reverts on ETH |
| 7   | Info | AtomWarden trust assumption |
| 8   | Info | withdrawDepositTo access control correct |
| 9   | Info | No post-transfer griefing |
| 10  | Info | No acceptOwnership race between users |

---

## 5. TrustSwapAndBridgeRouter.sol

| ID    | Sev  | Title |
|-------|------|-------|
| **H-01** | **Medium** | **Bridge fee quoted for minTrustOut but bridge uses amountOut** |
| H-02 | Info | _extractTokenAtOffset calldata read |
| H-03 | Info | Path length modulo check correct |
| H-04 | Low  | _validatePoolsExist vs execution (no TOCTOU) |
| H-05 | Info | swapAndBridgeWithETH no refund (by design) |

**H-01 Detail**: Bridge fee is quoted for `minTrustOut` before swap. Actual `amountOut` can be > minTrustOut. If Metalayer fee scales with amount, quoted fee may be insufficient for actual bridge.

---

## 6. BaseCurve.sol

| ID     | Sev  | Title |
|--------|------|-------|
| H-08   | Low  | Child bypass of internal checks (design) |
| H-09   | —    | Rounding consistency verified |
| H-10   | —    | Empty name check adequate |
| **H-11** | **Medium** | **Missing __gap for upgrade safety** |
| H-12   | —    | _checkWithdraw/_checkRedeem sufficient |

**H-11 Detail**: BaseCurve has no __gap. Adding state in upgrade would shift child storage slots.

---

## Priority Remediations

1. **H-01 / TrustSwapAndBridgeRouter**: Re-quote bridge fee with `amountOut` after swap.
2. **H-11 / BaseCurve**: Add `uint256[49] private __gap` to BaseCurve and children.
3. **TB-04 / TrustBonding**: Consider imputed claim for non-claimers to reduce gaming.
4. **PC-04 / ProgressiveCurve**: Handle donation scenario in previewWithdraw.
5. **OffsetProgressiveCurve Finding 1**: Add upper-bound check on offset in initialize.

---

## Heuristic Wiring

These heuristics are wired to the following contract scopes:

| Contract | Focus Lines | Heuristics |
|----------|-------------|------------|
| TrustBonding.sol | 347-395, 470-606 | claimRewards, utilization ratio, epoch boundaries |
| ProgressiveCurve.sol | 56-159 | initialize, previewMint/Withdraw, curve math |
| OffsetProgressiveCurve.sol | 61-160 | offset init, preview functions |
| AtomWallet.sol | 106-220 | execute, executeBatch, ownership |
| TrustSwapAndBridgeRouter.sol | 70-220 | swap+bridge flow, path validation |
| BaseCurve.sol | full | domain checks, upgrade safety |

# Heuristic Security Audit: TrustSwapAndBridgeRouter & BaseCurve

**Scope**: TrustSwapAndBridgeRouter.sol (lines 70-220), BaseCurve.sol (full)  
**Date**: 2026-03-09  
**Excluded**: M-01 stuck ETH refund, M-02 recipient validation (FIXED), M-03 stale bridge fee, L-01 allowance

---

## CONTRACT 1: TrustSwapAndBridgeRouter.sol

### H-01: Bridge Fee Quoted for minTrustOut but Actual Bridge Uses amountOut (MEDIUM)

**Location**: `swapAndBridgeWithETH` (L93-94, L115), `swapAndBridgeWithERC20` (L151-152, L169)

**Description**:  
The bridge fee is quoted via `quoteTransferRemote(..., minTrustOut)` before the swap. The swap enforces `amountOutMinimum: minTrustOut`, so the actual `amountOut` can be **greater than or equal to** `minTrustOut`. The bridge then transfers `amountOut` (not `minTrustOut`) with the fee quoted for `minTrustOut`.

**Analysis**:
- If Metalayer's `quoteTransferRemote` returns a fee that scales with transfer amount (e.g., gas cost for larger transfers), then when `amountOut > minTrustOut`, the quoted `bridgeFee` may be **insufficient** for bridging the actual amount.
- The bridge call `transferRemote{ value: bridgeFee }(..., amountOut, ...)` could fail if the hub expects more ETH for the larger amount.
- Conversely, if the fee is flat or sub-linear in amount, the user overpays.

**Recommendation**:  
Re-quote the bridge fee with `amountOut` after the swap and either:
1. Revert if `quoteTransferRemote(..., amountOut) > bridgeFee`, or
2. Use the re-quoted fee and require `msg.value >= newBridgeFee`, refunding excess.

---

### H-02: Path Validation – _extractTokenAtOffset Calldata Read Past Path (LOW / INFORMATIONAL)

**Location**: `_extractTokenAtOffset` (L236-242)

**Description**:  
For `path.length = 43`, the end-token check uses `offset = path.length - ADDR_SIZE = 23`. The assembly `calldataload(add(path.offset, 23))` loads 32 bytes from that offset. The path is only 43 bytes, so bytes 43–54 are read from **subsequent calldata** (e.g., next function parameters).

**Analysis**:
- `shr(96, ...)` uses only the rightmost 20 bytes of the 32-byte load, which correspond to path bytes 23–42 (the last token). The extra 12 bytes are discarded.
- The extracted address is therefore correct for valid path lengths. No bypass identified.
- **Informational**: Reading past the path is a code-quality concern; consider documenting or using a bounds-safe read if the ABI layout changes.

**Verdict**: No vulnerability; behavior is correct for current encoding.

---

### H-03: Path Length Modulo Check – Off-by-One Validation (INFORMATIONAL)

**Location**: `_validatePoolsExist` (L252)

**Description**:  
Path validity requires `(path.length - ADDR_SIZE) % HOP_SIZE == 0`. For `ADDR_SIZE = 20`, `HOP_SIZE = 23`:
- Valid: 43 (1 hop), 66 (2 hops), etc.
- Invalid: 44, 45, …, 65.

**Analysis**:
- The formula correctly enforces the packed format: `token0 (20) | tickSpacing (3) | token1 (20) | tickSpacing (3) | token2 (20) | ...`
- Last token is at `path.length - 20`. No off-by-one error found.

**Verdict**: Validation is correct.

---

### H-04: _validatePoolsExist vs Execution – Sandwich / TOCTOU (LOW)

**Location**: `_validatePoolsExist` (L89, L146) called before `exactInput` (L105-113, L158-167)

**Description**:  
Pools are validated and then used in the same transaction. Could state change between validation and execution?

**Analysis**:
- Both validation and swap occur in one transaction with no external calls in between that could change pool existence.
- Pool creation/destruction in the same block by another tx is possible in theory, but:
  - The router uses a fixed factory; pools are created by that factory.
  - Destroying a CL pool is uncommon; typically liquidity is removed but the pool contract remains.
- **Conclusion**: No practical sandwich/TOCTOU risk identified. Validation and execution are atomic.

---

### H-05: swapAndBridgeWithETH – No Refund of Excess ETH (INFORMATIONAL / BY DESIGN)

**Location**: `swapAndBridgeWithETH` (L70-118)

**Description**:  
Unlike `swapAndBridgeWithERC20` and `bridgeTrust`, `swapAndBridgeWithETH` does **not** call `_refundExcess`. User sends `msg.value`; `swapEth = msg.value - bridgeFee` is used for the swap.

**Analysis**:
- All non-fee ETH is used: `swapEth = msg.value - bridgeFee`, and the full `swapEth` is swapped. There is no separate "excess" to refund—unlike the ERC20 path where the user sends a fixed `amountIn` of tokens plus ETH for the bridge fee.
- If the user sends more ETH than intended, they simply swap more (and receive more TRUST). No ETH is left in the contract.
- **Design note**: Users cannot "overpay" ETH and get a refund; they must send exactly `bridgeFee + desired swap amount`. Consider documenting this in the interface.

---

### H-06: ERC20 Swap – Tokens on Revert (FALSE POSITIVE)

**Location**: `swapAndBridgeWithERC20` (L147, L158-167)

**Description**:  
`safeTransferFrom` moves tokens to the router before the swap. If the swap reverts, are tokens stuck?

**Analysis**:
- A revert in `exactInput` (e.g., slippage) reverts the entire transaction. All state changes, including `safeTransferFrom`, are rolled back.
- No stuck-token scenario on revert.

**Verdict**: No vulnerability.

---

### H-07: ERC20 Swap – Refund of Bridge Fee Excess (CORRECT)

**Location**: `swapAndBridgeWithERC20` (L172-174)

**Description**:  
`refundAmount = msg.value - bridgeFee` is refunded. The bridge fee is paid from `msg.value`; excess ETH is returned. Behavior is correct.

---

## CONTRACT 2: BaseCurve.sol

### H-08: Child Bypass of Internal Checks (LOW / DESIGN)

**Location**: `_checkCurveDomains`, `_checkMintBounds`, `_checkWithdraw`, `_checkDepositBounds`, etc. (L172-212)

**Description**:  
BaseCurve exposes internal helpers for bounds and domain checks. Children override `previewDeposit`, `previewMint`, `convertToShares`, etc., and are responsible for calling these helpers.

**Analysis**:
- A malicious or buggy child could override `previewDeposit` and omit `_checkDepositBounds` or `_checkDepositOut`, potentially allowing invalid states.
- Current implementations (`ProgressiveCurve`, `OffsetProgressiveCurve`) call the helpers correctly.
- BaseCurve cannot enforce usage; this is an inherent limitation of the abstract design.

**Recommendation**:  
Document that all children must invoke the appropriate checks. Consider a modifier or wrapper pattern if stricter enforcement is desired.

---

### H-09: convertToShares / convertToAssets vs preview* Rounding Consistency (VERIFIED)

**Location**: BaseCurve (L127-156), ProgressiveCurve, OffsetProgressiveCurve

**Description**:  
ERC-4626 expects:
- `previewDeposit` ≈ `convertToShares` (both round down for shares)
- `previewRedeem` ≈ `convertToAssets` (both round down for assets)
- `previewMint` rounds up; `previewWithdraw` rounds up

**Analysis**:
- `ProgressiveCurve` and `OffsetProgressiveCurve` use the same internal `_convertToShares` / `_convertToAssets` for both `previewDeposit`/`convertToShares` and `previewRedeem`/`convertToAssets`.
- Tests confirm `previewDeposit == convertToShares` and `previewRedeem == convertToAssets`.
- `previewMint` uses `PCMath.mulUp`; `previewWithdraw` uses `PCMath.divUp`. Rounding directions match the spec.

**Verdict**: Rounding is consistent.

---

### H-10: __BaseCurve_init – Empty Name Check (ADEQUATE)

**Location**: `__BaseCurve_init` (L42-50)

**Description**:  
Only validation is `bytes(_name).length == 0` → revert.

**Analysis**:
- Prevents empty names. No need for format validation (e.g., whitespace-only) unless the protocol requires it.
- Other init params (e.g., slope, offset) are validated in child initializers.

**Verdict**: Sufficient for the base contract.

---

### H-11: Storage Layout – Missing __gap in BaseCurve (MEDIUM for Upgrades)

**Location**: BaseCurve.sol – no `__gap` array

**Description**:  
BaseCurve is `Initializable` and intended for upgradeable proxies. It has one state variable: `string name`. `ProgressiveCurve` and `OffsetProgressiveCurve` add `SLOPE`, `HALF_SLOPE`, `MAX_SHARES`, `MAX_ASSETS` (and `OFFSET` for Offset). Other upgradeable contracts in the codebase (e.g., TrustBonding, VotingEscrow) use `uint256[50] private __gap`.

**Analysis**:
- Without a gap, adding new state in BaseCurve would shift storage slots of all inheriting contracts, causing storage collisions.
- ProgressiveCurve and OffsetProgressiveCurve also lack `__gap`. If BaseCurve is upgraded and gains state, child storage could be corrupted.

**Recommendation**:  
Add `uint256[49] private __gap` (or similar) to BaseCurve to reserve slots for future variables. Ensure children follow the same layout discipline.

---

### H-12: _checkWithdraw / _checkRedeem – Edge Cases (VERIFIED)

**Location**: `_checkWithdraw` (L172-174), `_checkRedeem` (L176-178)

**Description**:  
- `_checkWithdraw`: `assets > totalAssets` → revert  
- `_checkRedeem`: `shares > totalShares` → revert  

**Analysis**:
- `assets == totalAssets` and `shares == totalShares` are allowed (full withdraw/redeem).
- `totalAssets == 0` or `totalShares == 0` with non-zero request correctly reverts.
- No underflow risk; comparisons are safe.

**Verdict**: Checks are sufficient.

---

## Summary

| ID   | Severity   | Contract              | Status        |
|------|------------|------------------------|---------------|
| H-01 | Medium     | TrustSwapAndBridgeRouter | New finding   |
| H-02 | Info       | TrustSwapAndBridgeRouter | No vuln       |
| H-03 | Info       | TrustSwapAndBridgeRouter | No vuln       |
| H-04 | Low        | TrustSwapAndBridgeRouter | No vuln       |
| H-05 | Info       | TrustSwapAndBridgeRouter | By design     |
| H-06 | —          | TrustSwapAndBridgeRouter | False positive |
| H-07 | —          | TrustSwapAndBridgeRouter | Correct       |
| H-08 | Low        | BaseCurve              | Design note   |
| H-09 | —          | BaseCurve              | Verified      |
| H-10 | —          | BaseCurve              | Adequate      |
| H-11 | Medium     | BaseCurve              | New finding   |
| H-12 | —          | BaseCurve              | Verified      |

---

## Priority Recommendations

1. **H-01**: Re-quote bridge fee with `amountOut` after swap; ensure sufficient ETH for actual bridge amount.
2. **H-11**: Add `__gap` to BaseCurve (and children) for upgrade safety.
3. **H-05**: Document that `swapAndBridgeWithETH` uses all `msg.value - bridgeFee` for the swap (no refund).

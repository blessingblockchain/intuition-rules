# Heuristic Security Audit: OffsetProgressiveCurve & AtomWallet

**Auditor:** Agent 2  
**Date:** 2025-03-09  
**Scope:** OffsetProgressiveCurve.sol (lines 61-160), AtomWallet.sol (lines 106-220)

---

## CONTRACT 1: OffsetProgressiveCurve.sol

### Finding 1: OFFSET Can Cause Underflow in `initialize` When Too Large

**Severity:** Medium  
**Location:** Lines 69-70

```solidity
UD60x18 maxSharesUD = sub(sqrt(wrap(uMAX_UD60x18 / uUNIT)), OFFSET);
```

**Description:**  
The formula `maxSharesUD = sqrt(uMAX_UD60x18/uUNIT) - OFFSET` uses `sub()` from PRB Math. If `offset18 >= sqrt(uMAX_UD60x18/uUNIT)` (approximately 3.4e29 in 18-decimal format), the subtraction will underflow and revert. The `initialize` function does not validate that `offset18` is below this upper bound.

**Impact:**  
- Deployment/initialization failure if deployer accidentally passes an offset that is too large  
- No explicit bounds documentation or validation; deployers may not be aware of the constraint  
- Could brick curve deployment in upgrade or factory scenarios

**Recommendation:**  
Add an upper-bound check in `initialize`:

```solidity
UD60x18 sqrtMax = sqrt(wrap(uMAX_UD60x18 / uUNIT));
if (unwrap(OFFSET) >= unwrap(sqrtMax)) revert OffsetProgressiveCurve_OffsetTooLarge();
UD60x18 maxSharesUD = sub(sqrtMax, OFFSET);
```

---

### Finding 2: `previewWithdraw` Inner Underflow with Inconsistent (totalAssets, totalShares)

**Severity:** Low  
**Location:** Lines 159-161

```solidity
UD60x18 inner = sub(PCMath.square(s), deduct);
UD60x18 sharesUD = sub(s, sqrt(inner));
```

**Description:**  
`inner = s² - assets/HALF_SLOPE` where `s = totalShares + OFFSET`. If `totalAssets` is disproportionately large relative to `totalShares` (e.g., from airdrops, fee accrual, or other pool ratio adjustments), then `deduct` can exceed `s²`, causing `inner` to underflow in `sub()`. BaseCurve explicitly notes that ratio adjustments (fees, airdrops, etc.) are handled by MultiVault; the curve does not validate consistency of the `(totalAssets, totalShares)` pair.

**Impact:**  
- `previewWithdraw` reverts when the vault state is skewed  
- Could block withdrawals or integration paths that rely on previews  
- Same pattern exists in ProgressiveCurve (not offset-specific)

**Recommendation:**  
- Document that `(totalAssets, totalShares)` must be consistent with the curve  
- Consider adding a consistency check or explicit revert with a clear error when `deduct > s²` before calling `sub`  
- Ensure MultiVault never passes inconsistent state to the curve

---

### Finding 3: `previewMint` / `_convertToShares` — totalShares + OFFSET Overflow

**Severity:** Low (Informational)  
**Location:** Lines 132-133, 222

**Description:**  
`s = add(wrap(totalShares), OFFSET)`. If `totalShares + OFFSET` exceeds `uMAX_UD60x18`, the addition overflows. Given `_checkCurveDomains` enforces `totalShares <= MAX_SHARES` and `MAX_SHARES = sqrt(max) - OFFSET`, we have `totalShares + OFFSET <= sqrt(max)`, which is within bounds. No overflow under normal operation.

**Impact:**  
None under validated inputs.

**Recommendation:**  
No change required; document the invariant for future maintainers.

---

### Finding 4: Comparison to ProgressiveCurve — Offset-Specific Risks

**Description:**  
OffsetProgressiveCurve introduces `OFFSET` in all formulas where ProgressiveCurve uses `s = totalShares` directly. The main offset-specific risks are:

1. **Initialize underflow** (Finding 1): Unique to OffsetProgressiveCurve; ProgressiveCurve has no OFFSET.
2. **previewWithdraw inner underflow**: Same risk in both curves when `(totalAssets, totalShares)` is inconsistent.
3. **maxAssets formula**: `(square(maxShares+OFFSET) - squareUp(OFFSET)) * HALF_SLOPE` — the subtraction is safe when OFFSET is valid (maxShares + OFFSET = sqrt(max), so square equals the max value; squareUp(OFFSET) is smaller).

**Conclusion:**  
Offset adds the OFFSET underflow risk in `initialize` but does not introduce new attack vectors for normal operations. The math structure mirrors ProgressiveCurve with an offset shift.

---

## CONTRACT 2: AtomWallet.sol

### Finding 5: execute/executeBatch — No Drain of TrustBonding or MultiVault Protocol Funds

**Severity:** Informational (No Issue)  
**Location:** Lines 141-182, 321-326

**Description:**  
`execute` and `executeBatch` call arbitrary targets with `_call(dest, value, data)`. Reviewed whether the owner could drain TrustBonding or MultiVault protocol funds.

- **MultiVault.claimAtomWalletDepositFees**: Requires `msg.sender == atomWalletAddress`. When AtomWallet calls it via `execute`, `msg.sender` is the AtomWallet, so the check passes. Only fees attributable to that atom are transferred to the owner.
- **TrustBonding**: No function allows draining others’ funds; the owner can only interact with the wallet’s own positions.
- **Reentrancy**: `nonReentrant` modifier prevents reentrancy via callbacks.

**Impact:**  
No protocol drain vector identified.

**Recommendation:**  
None.

---

### Finding 6: executeBatch — Reverting Dest Can DoS the Batch

**Severity:** Low  
**Location:** Lines 161-182

**Description:**  
`executeBatch` iterates over `dest`, `values`, and `data`, calling `_call(dest[i], values[i], data[i])` for each. If a destination contract reverts on receiving ETH (e.g., `receive()` that reverts), the entire batch reverts. There is no per-call value validation or try/catch; a single failing call aborts the batch.

**Impact:**  
- Owner who signs a UserOp with a reverting destination causes the batch to fail  
- Bundler may waste gas; operation is self-inflicted  
- No direct protocol fund loss

**Recommendation:**  
- Document that all destinations must accept the specified `value` or the batch will revert  
- Consider optional “try/catch” semantics for non-critical calls if product requirements allow  
- Ensure frontends validate destinations before submitting UserOps

---

### Finding 7: Initial Owner (getAtomWarden) — Trust Assumption

**Severity:** Informational  
**Location:** Lines 116, 271

**Description:**  
`__Ownable_init(IMultiVault(_multiVault).getAtomWarden())` sets the AtomWarden as the initial owner. Before a user “claims” the wallet via `acceptOwnership`, the AtomWarden can:

- Call `execute` to move funds
- Call `transferOwnership` to a different address, front-running the intended user’s `acceptOwnership`

**Impact:**  
The AtomWarden is a trusted protocol role. Malicious or compromised AtomWarden could drain or reassign unclaimed wallets. This is a trust assumption, not a logic bug.

**Recommendation:**  
- Document the trust model for AtomWarden  
- Consider timelock or multi-sig for AtomWarden  
- Ensure AtomWarden key management follows security best practices

---

### Finding 8: withdrawDepositTo — onlyOwner Check

**Severity:** Informational (No Issue)  
**Location:** Lines 193-200

**Description:**  
`withdrawDepositTo` restricts calls to `msg.sender == owner() || msg.sender == address(this)`. Only the owner (or the wallet calling itself via `execute`) can withdraw the EntryPoint deposit. `addDeposit` is `payable` and public; anyone can add ETH to the wallet’s EntryPoint balance, but only the owner can withdraw it.

**Impact:**  
No drain vector; access control is correct.

**Recommendation:**  
None.

---

### Finding 9: isClaimed and Post-Transfer Griefing

**Severity:** Informational (No Issue)  
**Location:** Lines 232-235, 271

**Description:**  
After `acceptOwnership`, the new owner is stored and `isClaimed` is set. The previous owner (AtomWarden) loses all access. There is no window where the old owner can grief the new owner through ownership functions.

**Impact:**  
No griefing vector identified.

**Recommendation:**  
None.

---

### Finding 10: acceptOwnership — No Front-Run Race Between Users

**Severity:** Informational (No Issue)  
**Location:** Lines 224-235

**Description:**  
`acceptOwnership` requires `pendingOwner() == msg.sender`. Only the designated pending owner can accept. A different user cannot front-run and steal ownership.

**Impact:**  
No race condition between users.

**Recommendation:**  
None.

---

## Summary

| #   | Contract              | Severity   | Title                                              |
|-----|------------------------|------------|----------------------------------------------------|
| 1   | OffsetProgressiveCurve | Medium     | OFFSET underflow in `initialize` when too large   |
| 2   | OffsetProgressiveCurve | Low        | `previewWithdraw` inner underflow with skewed state|
| 3   | OffsetProgressiveCurve | Info       | Overflow analysis — no issue under valid inputs   |
| 4   | OffsetProgressiveCurve | Info       | Offset vs ProgressiveCurve comparison             |
| 5   | AtomWallet             | Info       | execute/executeBatch — no protocol drain           |
| 6   | AtomWallet             | Low        | executeBatch DoS if dest reverts on ETH            |
| 7   | AtomWallet             | Info       | AtomWarden trust assumption                        |
| 8   | AtomWallet             | Info       | withdrawDepositTo access control correct           |
| 9   | AtomWallet             | Info       | No post-transfer griefing                           |
| 10  | AtomWallet             | Info       | No acceptOwnership race between users              |

// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.29;

import { Test } from "forge-std/src/Test.sol";
import { TransparentUpgradeableProxy } from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import { ProgressiveCurve } from "src/protocol/curves/ProgressiveCurve.sol";
import { IBaseCurve } from "src/interfaces/IBaseCurve.sol";

/**
 * @title PoC: previewWithdraw underflow when square(s) rounds down and divUp rounds up
 * @notice Reproduces M-01: inner = sub(square(s), deduct) can underflow for specific (totalShares, totalAssets)
 */
contract ProgressiveCurvePreviewWithdrawUnderflowTest is Test {
    ProgressiveCurve public curve;
    uint256 public constant SLOPE = 2e18;

    function setUp() public {
        ProgressiveCurve impl = new ProgressiveCurve();
        TransparentUpgradeableProxy proxy = new TransparentUpgradeableProxy(
            address(impl),
            address(this),
            abi.encodeWithSelector(ProgressiveCurve.initialize.selector, "Test", SLOPE)
        );
        curve = ProgressiveCurve(address(proxy));
    }

    function test_previewWithdraw_underflowWhenTotalAssetsExceedsCurveFormula() public {
        // Curve-consistent state: totalAssets = curve formula for totalShares
        uint256 totalShares = 10e18;
        uint256 curveTotalAssets = curve.previewMint(totalShares, 0, 0);

        // Simulate donation: vault has 1 wei more than curve formula
        uint256 totalAssets = curveTotalAssets + 1;

        // User withdraws all assets (assets <= totalAssets, so valid per _checkWithdraw)
        uint256 assets = totalAssets;

        // BUG: deduct = divUp(assets, HALF_SLOPE) can exceed square(s) when totalAssets > curve formula
        vm.expectRevert();
        curve.previewWithdraw(assets, totalAssets, totalShares);
    }
}

// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";

import {BaseTest} from "test/BaseTest.t.sol";
import {HLConstants} from "@hyper-evm-lib/src/common/HLConstants.sol";
import {HLConversions} from "@hyper-evm-lib/src/common/HLConversions.sol";
import {CoreSimulatorLib} from "@hyper-evm-lib/test/simulation/CoreSimulatorLib.sol";

import {Account as ProtoAccount} from "src/Account.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract LiquidationTest is BaseTest {
    using SafeERC20 for IERC20;

    Vm.Wallet user;
    ProtoAccount account;
    address liquidator = makeAddr("liquidator");

    function setUp() public override {
        user = vm.createWallet("user");
        BaseTest.setUp();
        account = ProtoAccount(_createAccount(user));
        _increaseBal(USDC, liquidator, 1_000_000e6);
        vm.prank(liquidator);
        IERC20(USDC).forceApprove(address(creditor), type(uint256).max);
    }

    function _openLoan(uint256 colAmount, uint256 borrowAmount) internal {
        if (colAmount > 0) _increaseBal(COLLATERAL, user.addr, colAmount);
        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        account.depositBorrow(COLLATERAL, USDC, colAmount, borrowAmount, 0);
        vm.stopPrank();
    }

    function _setCoreSpot(uint256 usdc) internal {
        CoreSimulatorLib.forceAccountActivation(address(account));
        CoreSimulatorLib.forceSpotBalance(
            address(account), HLConstants.USDC_TOKEN_INDEX, HLConversions.evmToWei(USDC, usdc)
        );
    }

    function test_cannotLiquidateHealthyLoan() external {
        _openLoan(_col(50e18), 3_000e6);
        vm.prank(liquidator);
        vm.expectRevert(bytes4(keccak256("Creditor__NotLiquidatable()")));
        creditor.liquidate(address(account), COLLATERAL);
    }

    // Case 1: all collateral on EVM, synchronous
    function test_liquidateEvmOnly() external {
        _openLoan(_col(50e18), 3_500e6);
        _setOraclePrice(COLLATERAL, 80e8); // col 4000, limit 3200 < debt 3500

        uint256 poolBefore = IERC20(USDC).balanceOf(address(creditor));
        vm.prank(liquidator);
        creditor.liquidate(address(account), COLLATERAL);

        assertEq(creditor.currentDebt(address(account)), 0);
        assertEq(IERC20(USDC).balanceOf(address(creditor)), poolBefore + 3_500e6);
        // 3500 * 1.05 / 80 = 45.9375 COLLATERAL
        assertEq(IERC20(COLLATERAL).balanceOf(liquidator), _col(45.9375e18));
        assertEq(account.marginPerCreditor(COLLATERAL, address(creditor)), _col(50e18 - 45.9375e18));
        (address liq,,) = creditor.liquidations(address(account));
        assertEq(liq, address(0));
    }

    // Case 2: all collateral on Core, async
    function test_liquidateCoreOnly() external {
        _openLoan(0, 0);
        _setCoreSpot(5_000e6);
        vm.prank(user.addr);
        account.borrow(address(creditor), COLLATERAL, USDC, 3_700e6, 0);
        // push the loan over the threshold: Core value falls to 4_600
        CoreSimulatorLib.forceSpotBalance(
            address(account), HLConstants.USDC_TOKEN_INDEX, HLConversions.evmToWei(USDC, 4_600e6)
        );

        uint256 liquidatorBefore = IERC20(USDC).balanceOf(liquidator);
        vm.prank(liquidator);
        creditor.liquidate(address(account), COLLATERAL);
        assertEq(IERC20(USDC).balanceOf(liquidator), liquidatorBefore);
        (address liq,, uint256 bonus) = creditor.liquidations(address(account));
        assertEq(liq, liquidator);
        assertApproxEqAbs(bonus, 185e6, 100);

        // blocked while in liquidation
        vm.prank(liquidator);
        vm.expectRevert(bytes4(keccak256("Creditor__InLiquidation()")));
        creditor.liquidate(address(account), COLLATERAL);

        // settling before the bridge lands reverts
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientLiquidationFunds()")));
        creditor.settleLiquidation(address(account));

        creditor.bridgeLiquidationFunds(address(account));
        CoreSimulatorLib.nextBlock();
        assertApproxEqAbs(IERC20(USDC).balanceOf(address(account)), 3_885e6, 100);

        uint256 poolBefore = IERC20(USDC).balanceOf(address(creditor));
        creditor.settleLiquidation(address(account));
        assertApproxEqAbs(IERC20(USDC).balanceOf(address(creditor)), poolBefore + 3_700e6, 100);
        assertApproxEqAbs(IERC20(USDC).balanceOf(liquidator), liquidatorBefore + 185e6, 100);
        assertEq(creditor.currentDebt(address(account)), 0);
    }

    // Case 3: EVM + Core
    function test_liquidateEvmAndCore() external {
        _setCoreSpot(2_000e6);
        _openLoan(_col(20e18), 3_000e6);
        _setOraclePrice(COLLATERAL, 75e8); // 1500 + 2000 = 3500, limit 2800 < 3000

        uint256 poolBefore = IERC20(USDC).balanceOf(address(creditor));
        vm.prank(liquidator);
        creditor.liquidate(address(account), COLLATERAL);

        // EVM leg: all 20 COLLATERAL sold at oracle value (1500 USDC)
        assertEq(IERC20(COLLATERAL).balanceOf(liquidator), _col(20e18));
        assertEq(IERC20(USDC).balanceOf(address(creditor)), poolBefore + 1_500e6);
        assertApproxEqAbs(creditor.currentDebt(address(account)), 1_500e6, 100);
        (address liq,, uint256 bonus) = creditor.liquidations(address(account));
        assertEq(liq, liquidator);
        assertApproxEqAbs(bonus, 150e6, 100);

        creditor.bridgeLiquidationFunds(address(account));
        CoreSimulatorLib.nextBlock();
        creditor.settleLiquidation(address(account));

        assertApproxEqAbs(IERC20(USDC).balanceOf(address(creditor)), poolBefore + 3_000e6, 100);
        assertApproxEqAbs(IERC20(USDC).balanceOf(liquidator), 1_000_000e6 - 1_500e6 + 150e6, 100);
        assertEq(creditor.currentDebt(address(account)), 0);
    }

    function test_asyncLiquidationRevertsIfCoreCannotCoverRemainder() external {
        _setCoreSpot(1_000e6);
        _openLoan(_col(20e18), 2_200e6);
        _setOraclePrice(COLLATERAL, 50e8); // 1000 + 1000 = 2000, limit 1600 < 2200
        // remaining debt after EVM sale = 1200 > 1000 core -> reverts, pool not left short
        vm.prank(liquidator);
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientLiquidationFunds()")));
        creditor.liquidate(address(account), COLLATERAL);
    }

    // EVM covers the debt and part of the bonus; Core pays the bonus remainder
    function test_liquidateBonusSplitAcrossEvmAndCore() external {
        _setCoreSpot(200e6);
        _openLoan(_col(50e18), 3_500e6);
        _setOraclePrice(COLLATERAL, 71e8); // evm 3550: debt 3500 + 50 of the 175 bonus

        vm.prank(liquidator);
        creditor.liquidate(address(account), COLLATERAL);

        assertEq(IERC20(COLLATERAL).balanceOf(liquidator), _col(50e18));
        assertEq(creditor.currentDebt(address(account)), 0);
        (address liq,, uint256 bonus) = creditor.liquidations(address(account));
        assertEq(liq, liquidator);
        assertApproxEqAbs(bonus, 125e6, 100);

        // settling before bridging must not forfeit the bonus
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientLiquidationFunds()")));
        creditor.settleLiquidation(address(account));

        uint256 before = IERC20(USDC).balanceOf(liquidator);
        creditor.bridgeLiquidationFunds(address(account));
        CoreSimulatorLib.nextBlock();
        creditor.settleLiquidation(address(account));
        assertApproxEqAbs(IERC20(USDC).balanceOf(liquidator), before + 125e6, 100);
    }
}

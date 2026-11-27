// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";

import {BaseTest} from "test/BaseTest.t.sol";
import {PrecompileLib} from "@hyper-evm-lib/src/PrecompileLib.sol";
import {CoreSimulatorLib} from "@hyper-evm-lib/test/simulation/CoreSimulatorLib.sol";

import {Account as ProtoAccount} from "src/Account.sol";
import {LiqMath} from "src/libraries/LiqMath.sol";
import {WHYPE, USDC} from "src/Constants.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract AccountTest is BaseTest {
    using SafeERC20 for IERC20;

    Vm.Wallet user;
    ProtoAccount account;

    function setUp() public override {
        user = vm.createWallet("user");
        BaseTest.setUp();

        account = ProtoAccount(_createAccount(user));
    }

    function test_depositBorrowWithNoHlCoreMargin() external {
        uint256 colAmount = 50e18;
        uint256 borrowAmount = 1_000e6;

        _increaseBal(WHYPE, user.addr, colAmount);

        uint256 creditorBalBefore = IERC20(USDC).balanceOf(address(creditor));

        vm.startPrank(user.addr);
        IERC20(WHYPE).forceApprove(address(account), colAmount);
        account.depositBorrow(WHYPE, USDC, colAmount, borrowAmount, 0);
        vm.stopPrank();

        assertEq(IERC20(USDC).balanceOf(address(account)), 0);
        assertEq(IERC20(USDC).balanceOf(user.addr), borrowAmount);
        assertEq(IERC20(USDC).balanceOf(address(creditor)), creditorBalBefore - borrowAmount);
        assertEq(IERC20(WHYPE).balanceOf(address(account)), colAmount);
        assertEq(IERC20(WHYPE).balanceOf(user.addr), 0);
        assertEq(IERC20(WHYPE).balanceOf(address(creditor)), 0);

        uint256 colPrice = oracle.getPrice(WHYPE);
        uint256 debtPrice = oracle.getPrice(USDC);
        uint256 colUnit = 10 ** uint256(IERC20Metadata(WHYPE).decimals());
        uint256 debtUnit = 10 ** uint256(IERC20Metadata(USDC).decimals());
        uint256 colValue = LiqMath.collateralValue(colAmount, colPrice, colUnit);
        uint256 actualDebt = creditor.totalDebt();
        assertEq(actualDebt, borrowAmount);
        uint256 debtValue = LiqMath.debtValue(actualDebt, debtPrice, debtUnit);
        (uint256 currentBorrowIndex,,) = creditor.marketState();
        assertEq(
            creditor.scaledDebt(address(account)) * currentBorrowIndex / 1e27,
            actualDebt
        );
        assertEq(colValue, 5_000e18);
        assertEq(debtValue, 1_000e18);
        assertEq(debtValue * 10_000 / colValue, 2_000);
        assertEq(LiqMath.maxBorrowValue(colValue, creditor.ltv()), 3_750e18);
        assertEq(LiqMath.healthFactor(colValue, debtValue, creditor.liquidationThreshold()), 4e27);
    }

    function test_borrowCannotExceedLTV() external {
        uint256 colAmount = 50e18;
        uint256 borrowAmount = 4_000e6;

        _increaseBal(WHYPE, user.addr, colAmount);

        vm.startPrank(user.addr);
        IERC20(WHYPE).forceApprove(address(account), colAmount);
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        account.depositBorrow(WHYPE, USDC, colAmount, borrowAmount, 0);
        vm.stopPrank();
    }

    function test_initialBorrowActivatesHlCoreAccount() external {
        uint256 colAmount = 50e18;
        uint256 totalBorrowAmount = 1_000e6;
        uint256 hlCoreMarginAmount = totalBorrowAmount / 2;

        _increaseBal(WHYPE, user.addr, colAmount);

        assertEq(PrecompileLib.coreUserExists(address(account)), false, "Account Exists");

        vm.startPrank(user.addr);
        IERC20(WHYPE).forceApprove(address(account), colAmount);
        account.depositBorrow(WHYPE, USDC, colAmount, totalBorrowAmount, hlCoreMarginAmount);
        vm.stopPrank();

        CoreSimulatorLib.nextBlock();

        assertEq(PrecompileLib.coreUserExists(address(account)), true, "Account does not Exists");
    }

    function test_enableTradingOnHlCore() external {
        address mockApiWallet = makeAddr("ApiWallet");
        string memory mockApiWalletLabel = "ApiWallet_1";

        CoreSimulatorLib.forceAccountActivation(address(account));

        vm.prank(user.addr);
        account.enableTradingOnHlCore(mockApiWallet, mockApiWalletLabel);

        CoreSimulatorLib.nextBlock();
    }
}

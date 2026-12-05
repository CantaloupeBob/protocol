// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";

import {BaseTest} from "test/BaseTest.t.sol";
import {PrecompileLib} from "@hyper-evm-lib/src/PrecompileLib.sol";
import {CoreWriterLib} from "@hyper-evm-lib/src/CoreWriterLib.sol";
import {HLConstants} from "@hyper-evm-lib/src/common/HLConstants.sol";
import {HLConversions} from "@hyper-evm-lib/src/common/HLConversions.sol";
import {CoreSimulatorLib} from "@hyper-evm-lib/test/simulation/CoreSimulatorLib.sol";

import {Account as ProtoAccount} from "src/Account.sol";
import {Creditor} from "src/Creditor.sol";
import {LiqMath} from "src/libraries/LiqMath.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract AccountTest is BaseTest {
    using SafeERC20 for IERC20;

    uint32 private constant HYPE_PERP = 159;

    Vm.Wallet user;
    ProtoAccount account;

    function setUp() public override {
        user = vm.createWallet("user");
        BaseTest.setUp();

        account = ProtoAccount(_createAccount(user));
    }

    function test_depositBorrowWithNoHlCoreMargin() external {
        uint256 colAmount = _col(50e18);
        uint256 borrowAmount = 1_000e6;

        _increaseBal(COLLATERAL, user.addr, colAmount);

        uint256 creditorBalBefore = IERC20(USDC).balanceOf(address(creditor));

        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        account.depositBorrow(COLLATERAL, USDC, colAmount, borrowAmount, 0);
        vm.stopPrank();

        assertEq(IERC20(USDC).balanceOf(address(account)), 0);
        assertEq(IERC20(USDC).balanceOf(user.addr), borrowAmount);
        assertEq(IERC20(USDC).balanceOf(address(creditor)), creditorBalBefore - borrowAmount);
        assertEq(IERC20(COLLATERAL).balanceOf(address(account)), colAmount);
        assertEq(IERC20(COLLATERAL).balanceOf(user.addr), 0);
        assertEq(IERC20(COLLATERAL).balanceOf(address(creditor)), 0);

        uint256 colPrice = oracle.getPrice(COLLATERAL);
        uint256 debtPrice = oracle.getPrice(USDC);
        uint256 colUnit = 10 ** uint256(IERC20Metadata(COLLATERAL).decimals());
        uint256 debtUnit = 10 ** uint256(IERC20Metadata(USDC).decimals());
        uint256 colValue = LiqMath.collateralValue(colAmount, colPrice, colUnit);
        uint256 actualDebt = creditor.totalDebt();
        assertEq(actualDebt, borrowAmount);
        uint256 debtValue = LiqMath.debtValue(actualDebt, debtPrice, debtUnit);
        (uint256 currentBorrowIndex,,) = creditor.marketState();
        assertEq(creditor.scaledDebt(address(account)) * currentBorrowIndex / 1e27, actualDebt);
        assertEq(colValue, 5_000e18);
        assertEq(debtValue, 1_000e18);
        assertEq(debtValue * 10_000 / colValue, 2_000);
        assertEq(LiqMath.maxBorrowValue(colValue, creditor.ltv()), 3_750e18);
        assertEq(LiqMath.healthFactor(colValue, debtValue, creditor.liquidationThreshold()), 4e27);
    }

    function test_borrowCanUseCoreSpotAndPerpEquity() external {
        uint256 coreSpotEvmAmount = 3_000e6;
        uint256 corePerpEquity = 3_000e6;
        uint256 borrowAmount = 4_000e6;

        CoreSimulatorLib.forceAccountActivation(address(account));
        CoreSimulatorLib.forceSpotBalance(
            address(account), HLConstants.USDC_TOKEN_INDEX, HLConversions.evmToWei(USDC, coreSpotEvmAmount)
        );
        CoreSimulatorLib.forcePerpBalance(address(account), uint64(corePerpEquity));

        (uint256 coreSpotUsdc, int256 corePerpEquityUsdc) = account.getHlCoreBalances();
        assertEq(coreSpotUsdc, coreSpotEvmAmount);
        assertEq(corePerpEquityUsdc, int256(corePerpEquity));

        vm.startPrank(user.addr);
        account.depositCol(address(creditor), COLLATERAL, 0);
        account.borrow(address(creditor), USDC, borrowAmount, 0);
        vm.stopPrank();

        assertEq(IERC20(USDC).balanceOf(user.addr), borrowAmount);
        assertEq(creditor.scaledDebt(address(account)), borrowAmount);

        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        vm.prank(user.addr);
        account.borrow(address(creditor), USDC, 600e6, 0);
    }

    function test_borrowCannotExceedLTV() external {
        uint256 colAmount = _col(50e18);
        uint256 borrowAmount = 4_000e6;

        _increaseBal(COLLATERAL, user.addr, colAmount);

        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        account.depositBorrow(COLLATERAL, USDC, colAmount, borrowAmount, 0);
        vm.stopPrank();
    }

    function test_corePerpDeficitOffsetsEvmCollateral() external {
        uint256 colAmount = _col(50e18);

        _increaseBal(COLLATERAL, user.addr, colAmount);
        vm.mockCall(HLConstants.CORE_USER_EXISTS_PRECOMPILE_ADDRESS, abi.encode(address(account)), abi.encode(true));
        vm.mockCall(
            HLConstants.SPOT_BALANCE_PRECOMPILE_ADDRESS,
            abi.encode(address(account), HLConstants.USDC_TOKEN_INDEX),
            abi.encode(PrecompileLib.SpotBalance({total: 0, hold: 0, entryNtl: 0}))
        );
        vm.mockCall(
            HLConstants.ACCOUNT_MARGIN_SUMMARY_PRECOMPILE_ADDRESS,
            abi.encode(HLConstants.DEFAULT_PERP_DEX, address(account)),
            abi.encode(
                PrecompileLib.AccountMarginSummary({accountValue: int64(-1_000e6), marginUsed: 0, ntlPos: 0, rawUsd: 0})
            )
        );

        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        account.depositBorrow(COLLATERAL, USDC, colAmount, 3_001e6, 0);
        vm.stopPrank();
    }

    function test_repayAllowedWhileLiquidatable() external {
        uint256 colAmount = _col(50e18);
        uint256 borrowAmount = 3_500e6;
        uint256 repayAmount = 100e6;

        _increaseBal(COLLATERAL, user.addr, colAmount);
        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        account.depositBorrow(COLLATERAL, USDC, colAmount, borrowAmount, 0);
        vm.stopPrank();

        _setOraclePrice(COLLATERAL, 80e8);
        vm.startPrank(user.addr);
        IERC20(USDC).forceApprove(address(account), repayAmount);
        account.repay(USDC, repayAmount);
        vm.stopPrank();

        assertEq(creditor.currentDebt(address(account)), borrowAmount - repayAmount);
    }

    function test_cannotWithdrawCollateralWhileLiquidatable() external {
        uint256 colAmount = _col(50e18);
        uint256 borrowAmount = 3_500e6;

        _increaseBal(COLLATERAL, user.addr, colAmount);
        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        account.depositBorrow(COLLATERAL, USDC, colAmount, borrowAmount, 0);
        vm.stopPrank();

        _setOraclePrice(COLLATERAL, 80e8);
        uint256 withdrawAmount = _col(1e18);
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        vm.prank(user.addr);
        account.withdrawCol(address(creditor), COLLATERAL, withdrawAmount);
    }

    function test_cannotWithdrawPastLtvEvenIfAboveLiquidationThreshold() external {
        _increaseBal(COLLATERAL, user.addr, _col(50e18));
        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), type(uint256).max);
        account.depositBorrow(COLLATERAL, USDC, _col(50e18), 3_000e6, 0);

        uint256 tooMuch = _col(11e18);
        uint256 allowed = _col(10e18);
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        account.withdrawCol(address(creditor), COLLATERAL, tooMuch);

        account.withdrawCol(address(creditor), COLLATERAL, allowed);
        vm.stopPrank();
    }

    function test_loanCollateralIsFixedWhileCollateralOrDebtRemains() external {
        uint256 colAmount = _col(50e18);
        _increaseBal(COLLATERAL, user.addr, colAmount);
        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), type(uint256).max);
        account.depositBorrow(COLLATERAL, USDC, colAmount, 1_000e6, 0);

        vm.expectRevert(bytes4(keccak256("Account__LoanMismatch()")));
        account.depositCol(address(creditor), USDC, 1);
        vm.expectRevert(bytes4(keccak256("Account__LoanMismatch()")));
        account.borrow(address(0xBEEF), USDC, 1, 0);
        vm.expectRevert(bytes4(keccak256("Account__LoanMismatch()")));
        account.withdrawCol(address(creditor), USDC, 0);

        IERC20(USDC).forceApprove(address(account), type(uint256).max);
        _increaseBal(USDC, user.addr, 1_000e6);
        account.repayWithdraw(COLLATERAL, USDC, colAmount, 1_000e6, 0);
        vm.stopPrank();

        (, address boundAsset, uint256 boundAmount) = account.loan();
        assertEq(boundAsset, COLLATERAL);
        assertEq(boundAmount, 0);
    }

    function test_depositColIsOwnerOnly() external {
        address stranger = makeAddr("stranger");
        uint256 amount = _col(1e18);
        _increaseBal(COLLATERAL, stranger, amount);
        vm.startPrank(stranger);
        IERC20(COLLATERAL).forceApprove(address(account), type(uint256).max);
        vm.expectRevert();
        account.depositCol(address(creditor), COLLATERAL, amount);
        vm.stopPrank();
    }

    /// Testnet workaround: EVM -> Core bridging is broken there, so `borrow` forwards the margin to the funder EOA
    /// instead of bridging it. The Account itself is not activated on Core by a borrow.
    function test_borrowForwardsMarginToFunderEoa() external {
        address funderEOA = 0xadDC5336169ef173709b47A604c144bE0b4fD539;
        uint256 colAmount = _col(50e18);
        uint256 totalBorrowAmount = 1_000e6;
        uint256 hlCoreMarginAmount = totalBorrowAmount / 2;

        _increaseBal(COLLATERAL, user.addr, colAmount);
        uint256 funderBefore = IERC20(USDC).balanceOf(funderEOA);
        uint256 userBefore = IERC20(USDC).balanceOf(user.addr);

        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        account.depositBorrow(COLLATERAL, USDC, colAmount, totalBorrowAmount, hlCoreMarginAmount);
        vm.stopPrank();
        CoreSimulatorLib.nextBlock();

        assertEq(IERC20(USDC).balanceOf(funderEOA) - funderBefore, hlCoreMarginAmount, "margin not forwarded");
        assertEq(IERC20(USDC).balanceOf(user.addr) - userBefore, totalBorrowAmount - hlCoreMarginAmount);
        assertEq(IERC20(USDC).balanceOf(address(account)), 0);
        assertFalse(PrecompileLib.coreUserExists(address(account)), "borrow must not activate the Account on Core");
    }

    function test_depositHlCoreMarginToPerpWhenCoreUserExists() external {
        uint256 amount = 100e6;
        _increaseBal(USDC, user.addr, amount);
        CoreSimulatorLib.forceAccountActivation(address(account));
        CoreSimulatorLib.forceSpotBalance(address(account), HLConstants.USDC_TOKEN_INDEX, 0);
        CoreSimulatorLib.forcePerpBalance(address(account), 0);

        vm.startPrank(user.addr);
        IERC20(USDC).forceApprove(address(account), amount);
        account.depositHlCoreMargin(amount, true);
        vm.stopPrank();
        CoreSimulatorLib.nextBlock();

        (uint256 coreSpotUsdc, int256 corePerpEquityUsdc) = account.getHlCoreBalances();
        assertEq(coreSpotUsdc, 0);
        assertEq(corePerpEquityUsdc, int256(amount));
        assertEq(IERC20(USDC).balanceOf(user.addr), 0);
        assertEq(IERC20(USDC).balanceOf(address(account)), 0);
    }

    function test_depositHlCoreMarginToSpotWhenCoreUserDoesNotExist() external {
        uint256 amount = 100e6;
        uint256 coreAccountActivationFee = 1e6;
        _increaseBal(USDC, user.addr, amount);
        assertFalse(PrecompileLib.coreUserExists(address(account)));

        vm.startPrank(user.addr);
        IERC20(USDC).forceApprove(address(account), amount);
        account.depositHlCoreMargin(amount, false);
        vm.stopPrank();
        CoreSimulatorLib.nextBlock();

        assertTrue(PrecompileLib.coreUserExists(address(account)));
        (uint256 coreSpotUsdc, int256 corePerpEquityUsdc) = account.getHlCoreBalances();
        assertEq(coreSpotUsdc, amount - coreAccountActivationFee);
        assertEq(corePerpEquityUsdc, 0);
        assertEq(IERC20(USDC).balanceOf(user.addr), 0);
        assertEq(IERC20(USDC).balanceOf(address(account)), 0);
    }

    function test_depositHlCoreMarginToSpotWhenPerpNotRequested() external {
        uint256 amount = 100e6;
        _increaseBal(USDC, user.addr, amount);
        CoreSimulatorLib.forceAccountActivation(address(account));
        CoreSimulatorLib.forceSpotBalance(address(account), HLConstants.USDC_TOKEN_INDEX, 0);
        CoreSimulatorLib.forcePerpBalance(address(account), 0);

        vm.startPrank(user.addr);
        IERC20(USDC).forceApprove(address(account), amount);
        account.depositHlCoreMargin(amount, false);
        vm.stopPrank();
        CoreSimulatorLib.nextBlock();

        (uint256 coreSpotUsdc, int256 corePerpEquityUsdc) = account.getHlCoreBalances();
        assertEq(coreSpotUsdc, amount);
        assertEq(corePerpEquityUsdc, 0);
        assertEq(IERC20(USDC).balanceOf(user.addr), 0);
        assertEq(IERC20(USDC).balanceOf(address(account)), 0);
    }

    function _spotToPerpCoreTransfer(uint256 evmUsdcAmount) private {
        assertTrue(PrecompileLib.coreUserExists(address(account)), "Account does not Exist on Core");

        uint64 spotWei = HLConversions.evmToWei(USDC, evmUsdcAmount);
        uint64 perpAmount = HLConversions.weiToPerp(spotWei);
        uint64 spotBefore = PrecompileLib.spotBalance(address(account), HLConstants.USDC_TOKEN_INDEX).total;
        uint64 perpBefore = hlCore.readPerpBalance(address(account));
        assertGe(spotBefore, spotWei, "insufficient Core spot balance");

        vm.prank(address(account));
        CoreWriterLib.transferUsdClass(perpAmount, true);
        CoreSimulatorLib.nextBlock();

        assertEq(
            PrecompileLib.spotBalance(address(account), HLConstants.USDC_TOKEN_INDEX).total,
            spotBefore - spotWei,
            "USD class transfer did not debit Core spot"
        );
        assertEq(
            hlCore.readPerpBalance(address(account)), perpBefore + perpAmount, "USD class transfer did not credit perp"
        );
    }

    function _openPerpPosition(uint64 perpBaseTokenIndex, uint32 perpAsset, bool isBuy, uint256 evmPerpSize) private {
        PrecompileLib.TokenInfo memory baseTokenInfo = PrecompileLib.tokenInfo(perpBaseTokenIndex);
        PrecompileLib.PerpAssetInfo memory perpInfo = PrecompileLib.perpAssetInfo(perpAsset);
        assertEq(baseTokenInfo.szDecimals, perpInfo.szDecimals);
        assertEq(baseTokenInfo.weiDecimals, 8);

        uint64 baseWei = HLConversions.evmToWei(perpBaseTokenIndex, evmPerpSize);
        uint64 sizeAtPerpPrecision = HLConversions.weiToSz(perpBaseTokenIndex, baseWei);
        uint64 orderSize = HLConversions.szToWei(perpBaseTokenIndex, sizeAtPerpPrecision);
        assertGt(orderSize, 0);

        uint64 markPx = PrecompileLib.markPx(perpAsset);
        assertGt(markPx, 0);
        CoreSimulatorLib.setMarkPx(perpAsset, markPx);
        uint64 limitPx = uint64(PrecompileLib.normalizedMarkPx(perpAsset) * 100);

        vm.prank(address(account));
        CoreWriterLib.placeLimitOrder(perpAsset, isBuy, limitPx, orderSize, false, HLConstants.LIMIT_ORDER_TIF_IOC, 1);
        CoreSimulatorLib.nextBlock();
    }

    function test_repayMaxClearsDebtIncludingAccruedInterest() external {
        uint256 colAmount = _col(50e18);
        _increaseBal(COLLATERAL, user.addr, colAmount);
        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), type(uint256).max);
        account.depositBorrow(COLLATERAL, USDC, colAmount, 1_000e6, 0);

        vm.warp(block.timestamp + 90 days);
        uint256 debt = creditor.currentDebt(address(account));
        assertGt(debt, 1_000e6);

        _increaseBal(USDC, user.addr, debt);
        IERC20(USDC).forceApprove(address(account), type(uint256).max);
        account.repayWithdraw(COLLATERAL, USDC, colAmount, type(uint256).max, 0);
        vm.stopPrank();

        assertEq(creditor.scaledDebt(address(account)), 0);
        assertEq(IERC20(COLLATERAL).balanceOf(user.addr), colAmount);
    }

    function test_creditorUpgradeIsOwnerOnly() external {
        address newImpl = address(new Creditor(address(addressRegistry)));
        address creditorOwner = creditor.owner();

        vm.expectRevert();
        creditor.upgradeToAndCall(newImpl, "");

        vm.prank(creditorOwner);
        creditor.upgradeToAndCall(newImpl, "");
        assertEq(creditor.owner(), creditorOwner);
    }

    function test_borrowMustUseCreditorAsset() external {
        uint256 colAmount = _col(50e18);
        _increaseBal(COLLATERAL, user.addr, colAmount);
        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        account.depositCol(address(creditor), COLLATERAL, colAmount);

        vm.expectRevert(bytes4(keccak256("Account__LoanMismatch()")));
        account.borrow(address(creditor), COLLATERAL, 1e6, 0);
        vm.stopPrank();
    }
}

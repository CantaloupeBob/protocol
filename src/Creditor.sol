// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {InterestMath} from "src/libraries/InterestMath.sol";
import {LiqMath} from "src/libraries/LiqMath.sol";

import {IAccountFactory} from "src/interfaces/IAccountFactory.sol";
import {IAccount} from "src/interfaces/IAccount.sol";
import {IInterestRateStrategy} from "src/interfaces/IInterestRateStrategy.sol";
import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";
import {ICreditor} from "src/interfaces/ICreditor.sol";
import {IOracle} from "src/interfaces/IOracle.sol";

contract Creditor is ICreditor, ERC4626Upgradeable, OwnableUpgradeable {
    using SafeERC20 for IERC20;

    uint256 private constant RAY = 1e27;
    uint256 private constant CORE_USDC_VALUE_SCALE = 1e12;

    error Creditor__ZA();
    error Creditor__DepositCapExceeded();
    error Creditor__BorrowCapExceeded();
    error Creditor__AvailableAssetsExceeded();
    error Creditor__InvalidAccount();
    error Creditor__InvalidRepayment();
    error Creditor__InsufficientColValue();

    struct InitParams {
        string name;
        string symbol;
        address asset;
        address owner;
        address interestRateStrategy;
        uint256 borrowCap;
        uint256 depositCap;
        uint256 liquidationBonus;
        uint256 liquidationThreshold;
        uint256 ltv;
    }

    struct MarketState {
        uint256 currentBorrowIndex;
        uint256 currentBorrowRate;
        uint40 lastUpdatedTimestamp;
    }

    IAddressRegistry public immutable REGISTRY;

    IInterestRateStrategy public interestRateStrategy;
    MarketState public marketState;
    uint256 public totalScaledDebt;
    uint256 public borrowCap;
    uint256 public depositCap;
    uint256 public liquidationBonus;
    uint256 public liquidationThreshold;
    uint256 public ltv;

    mapping(address borrower => uint256) public scaledDebt;

    modifier onlyAccount() {
        require(
            IAccountFactory(REGISTRY.accountFactory()).accountToUser(msg.sender) != address(0),
            Creditor__InvalidAccount()
        );
        _;
    }

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor(address addressRegistry) {
        require(addressRegistry != address(0), Creditor__ZA());
        _disableInitializers();
        REGISTRY = IAddressRegistry(addressRegistry);
    }

    function asset() public view override(ERC4626Upgradeable, ICreditor) returns (address) {
        return super.asset();
    }

    function initialize(InitParams calldata params) external initializer {
        require(params.owner != address(0), Creditor__ZA());

        __Ownable_init(params.owner);
        __ERC4626_init(IERC20(params.asset));
        __ERC20_init(params.name, params.symbol);

        interestRateStrategy = IInterestRateStrategy(params.interestRateStrategy);
        borrowCap = params.borrowCap;
        depositCap = params.depositCap;
        liquidationBonus = params.liquidationBonus;
        liquidationThreshold = params.liquidationThreshold;
        ltv = params.ltv;
        marketState =
            MarketState({currentBorrowIndex: RAY, currentBorrowRate: 0, lastUpdatedTimestamp: uint40(block.timestamp)});
    }

    function borrow(address colAsset, uint256 assets) external onlyAccount {
        require(assets <= availableAssets(), Creditor__AvailableAssetsExceeded());
        require(assets + totalDebt() <= borrowCap, Creditor__BorrowCapExceeded());

        uint256 pledgedColAmount = IAccount(msg.sender).marginPerCreditor(colAsset, address(this));
        uint256 debtAfterBorrow = _currentDebt(msg.sender) + assets;
        _validateCollateralization(msg.sender, colAsset, pledgedColAmount, debtAfterBorrow, ltv);

        uint256 latestBorrowIndex = _accrueInterest();
        uint256 sDebt = InterestMath.toScaledDebt(assets, latestBorrowIndex);

        scaledDebt[msg.sender] += sDebt;
        totalScaledDebt += sDebt;

        IERC20(asset()).safeTransfer(msg.sender, assets);
        _updateBorrowRate();
    }

    function repay(uint256 assets) external onlyAccount {
        uint256 latestBorrowIndex = _accrueInterest();
        uint256 sDebt = scaledDebt[msg.sender];
        uint256 actualDebt = InterestMath.toActualDebt(sDebt, latestBorrowIndex);

        require(assets <= actualDebt && assets != 0, Creditor__InvalidRepayment());

        uint256 scaledRepayment = InterestMath.scaledDebtReduction(assets, latestBorrowIndex);

        scaledDebt[msg.sender] -= scaledRepayment;
        totalScaledDebt -= scaledRepayment;

        IERC20(asset()).safeTransferFrom(msg.sender, address(this), assets);
        _updateBorrowRate();
    }

    function _accrueInterest() private returns (uint256) {
        uint40 time = uint40(block.timestamp);
        uint256 latestBorrowIndex = _currentBorrowIndex();

        marketState.currentBorrowIndex = latestBorrowIndex;
        marketState.lastUpdatedTimestamp = time;
        return latestBorrowIndex;
    }

    function _currentBorrowIndex() private view returns (uint256) {
        MarketState memory market = marketState;
        uint40 elapsed = uint40(block.timestamp) - market.lastUpdatedTimestamp;
        return InterestMath.normalizedBorrowIndex(market.currentBorrowIndex, market.currentBorrowRate, elapsed);
    }

    function _validateCollateralization(
        address borrower,
        address colAsset,
        uint256 pledgedColAmount,
        uint256 debtAmount,
        uint256 maxLtv
    ) private view {
        IOracle oracle = IOracle(REGISTRY.oracle());
        uint256 colValue = LiqMath.collateralValue(
            pledgedColAmount, oracle.getPrice(colAsset), 10 ** uint256(IERC20Metadata(colAsset).decimals())
        );
        uint256 debtValue =
            LiqMath.debtValue(debtAmount, oracle.getPrice(asset()), 10 ** uint256(IERC20Metadata(asset()).decimals()));

        (uint256 coreSpotUsdc, int256 perpEquityUsdc) = IAccount(borrower).getHlCoreBalances();
        colValue += coreSpotUsdc * CORE_USDC_VALUE_SCALE;
        if (perpEquityUsdc > 0) {
            colValue += uint256(perpEquityUsdc) * CORE_USDC_VALUE_SCALE;
        } else if (perpEquityUsdc < 0) {
            uint256 perpDeficit = uint256(-perpEquityUsdc) * CORE_USDC_VALUE_SCALE;
            colValue = perpDeficit >= colValue ? 0 : colValue - perpDeficit;
        }

        require(LiqMath.isBorrowAllowed(colValue, debtValue, maxLtv), Creditor__InsufficientColValue());
    }

    function validateWithdrawal(address colAsset, uint256 remainingColAmount, uint256 debtAmount)
        external
        view
        onlyAccount
    {
        _validateCollateralization(msg.sender, colAsset, remainingColAmount, debtAmount, liquidationThreshold);
    }

    function _updateBorrowRate() private {
        uint256 currentUtilization = utilization();
        marketState.currentBorrowRate = interestRateStrategy.calculateBorrowRate(currentUtilization);
    }

    function availableAssets() public view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this));
    }

    function currentDebt(address borrower) external view override returns (uint256) {
        return _currentDebt(borrower);
    }

    function _currentDebt(address borrower) private view returns (uint256) {
        return InterestMath.toActualDebt(scaledDebt[borrower], _currentBorrowIndex());
    }

    function totalDebt() public view returns (uint256) {
        return InterestMath.toActualDebt(totalScaledDebt, _currentBorrowIndex());
    }

    function totalAssets() public view override returns (uint256) {
        return availableAssets() + totalDebt();
    }

    function utilization() public view returns (uint256) {
        uint256 debt = totalDebt();
        uint256 assets = totalAssets();
        if (assets == 0) return 0;
        return InterestMath.rayDiv(debt, assets);
    }

    function maxDeposit(address) public view override returns (uint256) {
        uint256 assets = totalAssets();
        /// @dev `assets` can exceed `_depositCap` when interest is repaid
        return assets >= depositCap ? 0 : depositCap - assets;
    }

    function maxMint(address receiver) public view override returns (uint256) {
        return previewDeposit(maxDeposit(receiver));
    }

    function maxWithdraw(address owner) public view override returns (uint256) {
        uint256 owedAssets = previewRedeem(balanceOf(owner));
        uint256 withdrawableAssets = availableAssets();
        return owedAssets >= withdrawableAssets ? withdrawableAssets : owedAssets;
    }

    function maxRedeem(address owner) public view override returns (uint256) {
        uint256 liquidShares = convertToShares(availableAssets());
        uint256 ownerShares = balanceOf(owner);
        return ownerShares >= liquidShares ? liquidShares : ownerShares;
    }

    /// @dev Utilization changes with every deposit, so accrue at the old rate first and then re-price.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        _accrueInterest();
        super._deposit(caller, receiver, assets, shares);
        _updateBorrowRate();
    }

    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
    {
        _accrueInterest();
        super._withdraw(caller, receiver, owner, assets, shares);
        _updateBorrowRate();
    }

    function setInterestRateStrategy(address newStrategy) external onlyOwner {
        interestRateStrategy = IInterestRateStrategy(newStrategy);
    }
}

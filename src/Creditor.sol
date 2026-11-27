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
import {IInterestRateStrategy} from "src/interfaces/IInterestRateStrategy.sol";
import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";
import {ICreditor} from "src/interfaces/ICreditor.sol";
import {IOracle} from "src/interfaces/IOracle.sol";

import {console} from "forge-std/console.sol";



contract Creditor is ICreditor, ERC4626Upgradeable, OwnableUpgradeable {
    using SafeERC20 for IERC20;

    uint256 private constant RAY = 1e27;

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

    function borrow(address colToken, uint256 colAmount, uint256 assets) external onlyAccount {
        require(assets <= availableAssets(), Creditor__AvailableAssetsExceeded());
        require(assets + totalDebt() <= borrowCap, Creditor__BorrowCapExceeded());
        _validateLTV(colToken, colAmount, assets);

        uint256 latestBorrowIndex = _accrueInterest();
        uint256 sDebt = InterestMath.toScaledDebt(assets, latestBorrowIndex);

        scaledDebt[msg.sender] += sDebt;
        totalScaledDebt += sDebt;

        IERC20(asset()).safeTransfer(msg.sender, assets);
        _updateBorrowRate();
    }

    function repay(address colToken, uint256 colAmount, uint256 assets) external onlyAccount {
        uint256 latestBorrowIndex = _accrueInterest();
        uint256 sDebt = scaledDebt[msg.sender];
        uint256 actualDebt = InterestMath.toActualDebt(sDebt, latestBorrowIndex);

        require(assets <= actualDebt && assets != 0, Creditor__InvalidRepayment());
        // _validateLTV(colToken, colAmount, assets); // AUDIT - Need to vlidate that the repay amount does not put the loan into liquidation

        uint256 scaledRepayment = InterestMath.rayDiv(assets, latestBorrowIndex);

        scaledDebt[msg.sender] -= scaledRepayment;
        totalScaledDebt -= scaledRepayment;

        IERC20(asset()).safeTransferFrom(msg.sender, address(this), assets);
        _updateBorrowRate();
    }

    function _accrueInterest() private returns (uint256) {
        MarketState memory market = marketState;
        uint40 time = uint40(block.timestamp);
        uint40 elapsed = time - market.lastUpdatedTimestamp;

        marketState.currentBorrowIndex =
            InterestMath.normalizedBorrowIndex(market.currentBorrowIndex, market.currentBorrowRate, elapsed);
        marketState.lastUpdatedTimestamp = time;

        return marketState.currentBorrowIndex;
    }

    function _validateLTV(address colToken, uint256 colAmount, uint256 assets) private view {
        // TODO - Need to call into the msg.sender account and determine the Core spot balances
        IOracle oracle = IOracle(REGISTRY.oracle());
        uint256 colPrice = oracle.getPrice(colToken);
        uint256 assetPrice = oracle.getPrice(asset());
        uint256 colUnit = 10 ** uint256(IERC20Metadata(colToken).decimals());
        uint256 colValue = LiqMath.collateralValue(colAmount, colPrice, colUnit);
        uint256 debtUnit = 10 ** uint256(IERC20Metadata(asset()).decimals());
        uint256 dValue = LiqMath.debtValue(assets, assetPrice, debtUnit);
        require(LiqMath.isBorrowAllowed(colValue, dValue, ltv), Creditor__InsufficientColValue());
    }

    function _updateBorrowRate() private {
        uint256 currentUtilization = utilization();
        marketState.currentBorrowRate = interestRateStrategy.calculateBorrowRate(currentUtilization);
    }

    function availableAssets() public view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this));
    }

    function totalDebt() public view returns (uint256) {
        MarketState memory market = marketState;
        uint40 time = uint40(block.timestamp);
        uint40 elapsed = time - market.lastUpdatedTimestamp;
        uint256 currentIndex =
            InterestMath.normalizedBorrowIndex(market.currentBorrowIndex, market.currentBorrowRate, elapsed);
        return InterestMath.toActualDebt(totalScaledDebt, currentIndex);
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
        return previewRedeem(maxWithdraw(owner));
    }

    function setInterestRateStrategy(address newStrategy) external onlyOwner {
        interestRateStrategy = IInterestRateStrategy(newStrategy);
    }
}

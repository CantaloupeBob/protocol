// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {CoreWriterLib} from "@hyper-evm-lib/src/CoreWriterLib.sol";
import {PrecompileLib} from "@hyper-evm-lib/src/PrecompileLib.sol";

import {TOKEN_REGISTRY} from "src/Constants.sol";

import {IAccountFactory} from "src/interfaces/IAccountFactory.sol";
import {IAccount} from "src/interfaces/IAccount.sol";
import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";
import {ICreditor} from "src/interfaces/ICreditor.sol";
import {ITokenRegistry} from "@hyper-evm-lib/src/interfaces/ITokenRegistry.sol";

// AUDIT - Need to validate that the core account exists first before enabling
// api wallet trading
contract Account is IAccount, Initializable, OwnableUpgradeable {
    using SafeERC20 for IERC20;

    error Account__ZA();
    error Account__CannotRenounceOwnership();

    IAddressRegistry immutable REGISTRY;

    mapping(address colAsset => mapping(address creditor => uint256 reserved)) public marginPerCreditor;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor(address addressRegistry) {
        require(addressRegistry != address(0), Account__ZA());
        _disableInitializers();
        REGISTRY = IAddressRegistry(addressRegistry);
    }

    function initialize(address owner) external initializer {
        __Ownable_init(owner);
    }

    function depositCol(address creditor, address colAsset, uint256 amount) public {
        marginPerCreditor[colAsset][creditor] += amount;
        IERC20(colAsset).safeTransferFrom(msg.sender, address(this), amount);
    }

    function withdrawCol(address creditor, address colAsset, uint256 amount) public onlyOwner {
        marginPerCreditor[colAsset][creditor] -= amount;
        IERC20(colAsset).safeTransfer(msg.sender, amount);
    }

    function borrow(
        address creditor,
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 borrowAmount,
        uint256 marginAmount
    ) public onlyOwner {
        ICreditor(creditor).borrow(colAsset, colAmount, borrowAmount);
        uint256 loanAmount = borrowAmount - marginAmount;
        IERC20(debtAsset).safeTransfer(msg.sender, loanAmount);

        if (marginAmount > 0) {
            // AUDIT - Should we validate that the amount is enough to at least open a trade?
            // Or maybe it doesnt matter since we could just add margin to core in general this
            // way?
            CoreWriterLib.bridgeToCore(debtAsset, marginAmount);
        }
    }

    function repay(address debtAsset, uint256 repayAmount) public {}

    function depositBorrow(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 borrowAmount,
        uint256 marginAmount
    ) external {
        address creditor = REGISTRY.resolveCreditor(debtAsset);
        depositCol(creditor, colAsset, colAmount);
        borrow(creditor, colAsset, debtAsset, colAmount, borrowAmount, marginAmount);
    }

    function repayWithdraw(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 repayAmount,
        uint256 marginAmount
    ) external {
        repay(debtAsset, repayAmount);
        withdrawCol(REGISTRY.resolveCreditor(debtAsset), colAsset, colAmount);
    }

    function enableTradingOnHlCore(address apiWallet, string memory apiWalletName) external onlyOwner {
        CoreWriterLib.addApiWallet(apiWallet, apiWalletName);
    }

    function transferOwnership(address newOwner) public override onlyOwner {
        IAccountFactory(REGISTRY.accountFactory()).setAccountToUser(newOwner);
        super.transferOwnership(newOwner);
    }

    function renounceOwnership() public view override onlyOwner {
        revert Account__CannotRenounceOwnership();
    }

    function getHlCoreBalances(address tradedAsset, address marginAsset) public view {
        uint32 marginAssetIdx = ITokenRegistry(TOKEN_REGISTRY).getTokenIndex(marginAsset);
        uint32 tradedAssetIdx = ITokenRegistry(TOKEN_REGISTRY).getTokenIndex(tradedAsset);
        PrecompileLib.SpotBalance memory sb = PrecompileLib.spotBalance(address(this), marginAssetIdx);
        PrecompileLib.AccountMarginSummary memory ams =
            PrecompileLib.accountMarginSummary(marginAssetIdx, address(this));
        PrecompileLib.Position memory p = PrecompileLib.position(address(this), tradedAssetIdx);
    }
}

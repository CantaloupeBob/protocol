// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IAccount} from "src/interfaces/IAccount.sol";
import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";
import {ICreditor} from "src/interfaces/ICreditor.sol";

contract Account is IAccount, Initializable, OwnableUpgradeable {
    using SafeERC20 for ERC20;

    error Account__ZA();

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

    function deposit(address creditor, address colAsset, uint256 amount) public {
        marginPerCreditor[colAsset][creditor] += amount;
        ERC20(colAsset).safeTransferFrom(msg.sender, address(this), amount);
    }

    function withdraw(address creditor, address colAsset, uint256 amount) public onlyOwner {
        marginPerCreditor[colAsset][creditor] -= amount;
        ERC20(colAsset).safeTransfer(msg.sender, amount);
    }

    function borrow(address debtAsset, uint256 borrowAmount, uint256 marginAmount) public onlyOwner {}

    function repay(address debtAsset, uint256 repayAmount) public {}

    function depositBorrow(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 borrowAmount,
        uint256 marginAmount
    ) external {
        deposit(REGISTRY.resolveCreditor(debtAsset), colAsset, colAmount);
        borrow(debtAsset, borrowAmount, marginAmount);
    }

    function repayWithdraw(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 repayAmount,
        uint256 marginAmount
    ) external {
        repay(debtAsset, repayAmount);
        withdraw(REGISTRY.resolveCreditor(debtAsset), colAsset, colAmount);
    }

    // @AUDIT - NEED TO OVERIDE AND UPDATE THE FACTORY USER -> ACCOUNT MAPPING WITH USER CHANGES OWNERSHIP OF THE CONTRACT DIRECTLY
}

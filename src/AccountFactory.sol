// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {BeaconProxy} from "@openzeppelin/contracts/proxy/beacon/BeaconProxy.sol";

import {IAccount} from "src/interfaces/IAccount.sol";

contract AccountFactory is UUPSUpgradeable, Initializable, OwnableUpgradeable {
    error AccountFactory__ZA();
    error AccountFactory__AccountExists();
    error AccountFactory__InvalidAccount();

    event CreateAccount(address indexed accountOwner, address indexed account);

    UpgradeableBeacon public accountBeacon;

    mapping(address account => address user) public accountToUser;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accountImplementation, address owner) external initializer {
        require(owner != address(0), AccountFactory__ZA());
        require(accountImplementation != address(0), AccountFactory__ZA());

        __Ownable_init(owner);

        accountBeacon = new UpgradeableBeacon(address(accountImplementation), owner);
    }

    function createAccount() external returns (address) {
        address accountAddr =
            address(new BeaconProxy(address(accountBeacon), abi.encodeCall(IAccount.initialize, (msg.sender))));

        require(accountToUser[accountAddr].code.length == 0, AccountFactory__AccountExists());

        accountToUser[accountAddr] = msg.sender;

        emit CreateAccount(msg.sender, accountAddr);
        return accountAddr;
    }

    function setAccountToUser(address newUser) external {
        require(accountToUser[msg.sender] != address(0), AccountFactory__InvalidAccount());
        accountToUser[msg.sender] = newUser;
    }

    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}
}

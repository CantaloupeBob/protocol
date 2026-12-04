// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Script, console} from "forge-std/Script.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";

import {AccountFactory} from "src/AccountFactory.sol";
import {Account as ProtocolAccount} from "src/Account.sol";

/// @notice Upgrades for an existing deployment. The broadcaster must be the owner of the factory proxy (and of the
/// Account beacon, which the factory sets to its owner at initialization).
///
///   forge script script/UpgradeScript.s.sol --sig "upgradeAccountFactory(address)" <factoryProxy> --rpc-url ... --broadcast
///   forge script script/UpgradeScript.s.sol --sig "upgradeAccount(address,address)" <factoryProxy> <addressRegistry> --rpc-url ... --broadcast
contract UpgradeScript is Script {
    address ACCOUNT_FACTORY = 0x40c89e1a210ce1F22978F3ED9DeB855e4Bc3096e;
    address ADDRESS_REGISTRY = 0xE228303dAdD0DD786DD2ACC493310936be674658;

    /// @notice Deploys a new AccountFactory implementation and points the factory proxy at it.
    function upgradeAccountFactory() external {
        vm.startBroadcast();
        address newImpl = address(new AccountFactory());
        UUPSUpgradeable(ACCOUNT_FACTORY).upgradeToAndCall(newImpl, "");
        vm.stopBroadcast();

        console.log("AccountFactory:", ACCOUNT_FACTORY);
        console.log("AccountFactory Implementation:", newImpl);
    }

    /// @notice Deploys a new Account implementation and upgrades the factory's beacon, which upgrades every Account.
    function upgradeAccount() external {
        UpgradeableBeacon beacon = AccountFactory(ACCOUNT_FACTORY).accountBeacon();

        vm.startBroadcast();
        address newImpl = address(new ProtocolAccount(ADDRESS_REGISTRY));
        beacon.upgradeTo(newImpl);
        vm.stopBroadcast();

        console.log("Account Beacon:", address(beacon));
        console.log("Account Implementation:", newImpl);
    }
}

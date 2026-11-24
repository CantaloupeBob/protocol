// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Script, console} from "forge-std/Script.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {AccountFactory} from "src/AccountFactory.sol";

contract DeployScript is Script {
    struct Core {
        address accountFactoryProxy;
        address accountFactoryImpl;
    }

    Core core;

    bool shouldBroadcast;

    function run() external {
        deployAccountFactory(true);
    }

    function deployAccountFactory(bool _shouldBroadcast) public {
        shouldBroadcast = _shouldBroadcast;

        (, address sender, address origin) = vm.readCallers();
        address deployer = shouldBroadcast ? origin : sender;

        _broadcast(deployer);
        address accountFactoryImpl = address(new AccountFactory());

        bytes memory initData = abi.encodeCall(AccountFactory.initialize, (accountFactoryImpl, deployer));

        _broadcast(deployer);
        address accountFactoryProxy = address(new ERC1967Proxy(accountFactoryImpl, initData));

        core.accountFactoryProxy = accountFactoryProxy;
        core.accountFactoryProxy = accountFactoryProxy;

        if (shouldBroadcast) {
            console.log("NestHandler Proxy:", core.accountFactoryProxy);
            console.log("NestHandler Implementation:", core.accountFactoryImpl);
        }
    }

    function _broadcast(address deployer) private {
        if (shouldBroadcast) {
            vm.broadcast(deployer);
        } else {
            vm.prank(deployer);
        }
    }
}

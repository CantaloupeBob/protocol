// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";

contract AddressRegistry is IAddressRegistry, UUPSUpgradeable, Initializable, OwnableUpgradeable {
    error AddressRegistry__ZA();
    error AddressRegistry__NoCreditor();
    error AddressRegistry__InvalidLength();

    address public accountFactory;
    address public oracle;
    mapping(address token => address creditor) private creditors;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address _owner) external initializer {
        require(_owner != address(0), AddressRegistry__ZA());
        __Ownable_init(_owner);
    }

    function setAccountFactory(address newFactory) external onlyOwner {
        require(newFactory != address(0), AddressRegistry__ZA());
        accountFactory = newFactory;
    }

    function setOracle(address newOracle) external onlyOwner {
        require(newOracle != address(0), AddressRegistry__ZA());
        oracle = newOracle;
    }

    function setCreditor(address token, address creditor) external onlyOwner {
        require(token != address(0) && creditor != address(0), AddressRegistry__ZA());
        creditors[token] = creditor;
    }

    function resolveCreditor(address token) external view returns (address) {
        address creditor = creditors[token];
        require(creditor != address(0), AddressRegistry__NoCreditor());
        return creditor;
    }

    function wire(
        address _accountFactory,
        address _oracle,
        address[] calldata _creditorTokens,
        address[] calldata _creditors
    ) external onlyOwner {
        require(_creditorTokens.length == _creditors.length, AddressRegistry__InvalidLength());

        accountFactory = _accountFactory;
        oracle = _oracle;

        for (uint256 i = 0; i < _creditors.length; i++) {
            creditors[_creditorTokens[i]] = _creditors[i];
        }
    }

    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}
}

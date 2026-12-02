// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Script, console} from "forge-std/Script.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {AccountFactory} from "src/AccountFactory.sol";
import {Account as ProtocolAccount} from "src/Account.sol";
import {Oracle} from "src/Oracle.sol";
import {PerpOracle} from "src/PerpOracle.sol";
import {MockBTC} from "src/mocks/MockBTC.sol";
import {AddressRegistry} from "src/AddressRegistry.sol";
import {InterestRateStrategy} from "src/InterestRateStrategy.sol";
import {Creditor} from "src/Creditor.sol";

import {HLConstants} from "@hyper-evm-lib/src/common/HLConstants.sol";

import {
    USDC_PRICE_FEED,
    ETH_PRICE_FEED,
    HYPE_PRICE_FEED,
    WETH,
    WHYPE,
    TESTNET_BTC_PERP_INDEX,
    isHyperEvmTestnet
} from "src/Constants.sol";

contract DeployScript is Script {
    struct Core {
        address addressRegistryImpl;
        address addressRegistry;
        address accountImpl;
        address accountFactoryImpl;
        address accountFactory;
        address oracle;
        address mockBtc;
        address interestRateStrategy;
        address creditorImpl;
        address creditor;
    }

    // Interest rate model: 4% base, 8% at the 80% kink, 83% at 100% utilization
    uint256 internal constant RATE_BASE = 0.04e27;
    uint256 internal constant RATE_SLOPE1 = 0.04e27;
    uint256 internal constant RATE_SLOPE2 = 0.75e27;
    uint256 internal constant RATE_OPTIMAL_USAGE = 0.8e27;

    Core core;
    bool shouldBroadcast;
    address deployer;

    function run() external {
        deployProtocol(true);
    }

    function deployProtocol(bool _shouldBroadcast) public {
        shouldBroadcast = _shouldBroadcast;
        (, address sender, address origin) = vm.readCallers();
        deployer = shouldBroadcast ? origin : sender;

        deployAddressRegistry();
        deployAccount();
        deployAccountFactory();
        deployOracle();
        deployInterestRateStrategy();
        deployUSDCCreditor();
        wireAddressRegistry();

        if (shouldBroadcast) {
            console.log("AddressRegistry Implementation:", core.addressRegistryImpl);
            console.log("AddressRegistry:", core.addressRegistry);
            console.log("Account Implementation:", core.accountImpl);
            console.log("AccountFactory Implementation:", core.accountFactoryImpl);
            console.log("AccountFactory:", core.accountFactory);
            console.log("Oracle:", core.oracle);
            if (core.mockBtc != address(0)) console.log("MockBTC:", core.mockBtc);
            console.log("InterestRateStrategy:", core.interestRateStrategy);
            console.log("Creditor Implementation:", core.creditorImpl);
            console.log("Creditor:", core.creditor);
        }
    }

    function deployAddressRegistry() public {
        _broadcast();
        address registryImpl = address(new AddressRegistry());
        bytes memory initData = abi.encodeCall(AddressRegistry.initialize, (deployer));

        _broadcast();
        address registry = address(new ERC1967Proxy(registryImpl, initData));

        core.addressRegistryImpl = registryImpl;
        core.addressRegistry = registry;
    }

    function deployAccountFactory() public {
        _broadcast();
        address accountFactoryImpl = address(new AccountFactory());
        bytes memory initData = abi.encodeCall(AccountFactory.initialize, (core.accountImpl, deployer));

        _broadcast();
        address accountFactory = address(new ERC1967Proxy(accountFactoryImpl, initData));

        core.accountFactory = accountFactory;
        core.accountFactoryImpl = accountFactoryImpl;
    }

    function deployAccount() public {
        _broadcast();
        address accountImpl = address(new ProtocolAccount(core.addressRegistry));
        core.accountImpl = accountImpl;
    }

    function deployOracle() public {
        if (isHyperEvmTestnet()) {
            _deployTestnetOracle();
            return;
        }

        address[] memory tokens = new address[](3);
        tokens[0] = HLConstants.usdc();
        tokens[1] = WETH;
        tokens[2] = WHYPE;
        address[] memory dataFeeds = new address[](3);
        dataFeeds[0] = USDC_PRICE_FEED;
        dataFeeds[1] = ETH_PRICE_FEED;
        dataFeeds[2] = HYPE_PRICE_FEED;
        uint256[] memory priceAges = new uint256[](3);
        uint256 oneHour = 3600;
        priceAges[0] = oneHour * 8;
        priceAges[1] = oneHour;
        priceAges[2] = oneHour;

        _broadcast();
        core.oracle = address(new Oracle(deployer, tokens, dataFeeds, priceAges));
    }

    /// @dev Testnet has no Chainlink feeds: USDC is pegged and a freshly deployed MockBTC is priced from the HyperCore BTC perp.
    function _deployTestnetOracle() internal {
        address[] memory tokens = new address[](2);
        tokens[0] = HLConstants.usdc();
        _broadcast();
        core.mockBtc = address(new MockBTC(deployer));
        tokens[1] = core.mockBtc;
        uint32[] memory perpIndexes = new uint32[](2);
        perpIndexes[0] = type(uint32).max;
        perpIndexes[1] = TESTNET_BTC_PERP_INDEX;

        _broadcast();
        core.oracle = address(new PerpOracle(deployer, tokens, perpIndexes));
    }

    function deployInterestRateStrategy() public {
        _broadcast();
        InterestRateStrategy strategy =
            new InterestRateStrategy(deployer, RATE_BASE, RATE_SLOPE1, RATE_SLOPE2, RATE_OPTIMAL_USAGE);
        core.interestRateStrategy = address(strategy);
    }

    function deployUSDCCreditor() public {
        _broadcast();
        address creditorImpl = address(new Creditor(core.addressRegistry));

        uint256 fivePercent = 500;
        uint256 eightyPercent = 8_000;
        uint256 seventyFivePercent = 7_500;

        Creditor.InitParams memory params = Creditor.InitParams({
            name: "USDC-Vault",
            symbol: "USDC-Vault",
            asset: HLConstants.usdc(),
            owner: deployer,
            interestRateStrategy: core.interestRateStrategy,
            borrowCap: type(uint256).max,
            depositCap: type(uint256).max,
            liquidationBonus: fivePercent,
            liquidationThreshold: eightyPercent,
            ltv: seventyFivePercent
        });

        bytes memory initData = abi.encodeCall(Creditor.initialize, (params));

        _broadcast();
        address creditor = address(new ERC1967Proxy(creditorImpl, initData));

        core.creditor = creditor;
        core.creditorImpl = creditorImpl;
    }

    function wireAddressRegistry() public {
        address[] memory tokens = new address[](1);
        tokens[0] = HLConstants.usdc();
        address[] memory creditors = new address[](1);
        creditors[0] = core.creditor;

        _broadcast();
        AddressRegistry(core.addressRegistry).wire(core.accountFactory, core.oracle, tokens, creditors);
    }

    function _broadcast() private {
        if (shouldBroadcast) {
            vm.broadcast(deployer);
        } else {
            vm.prank(deployer);
        }
    }
}

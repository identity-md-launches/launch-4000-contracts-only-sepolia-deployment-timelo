// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH10} from "../src/TimeLockMerkleDropH10.sol";
import {TreeDrop} from "./utils/TreeDrop.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @dev Does real work when paid, so a payment cut short of gas would show.
contract BookkeepingRecipient {
    uint256 public total;

    event Booked(uint256 amount);

    receive() external payable {
        total += msg.value;
        emit Booked(msg.value);
    }
}

/// @dev Uses the sweep's payment to try a claim, then sends half of the money back.
contract MeddlingRecipient {
    bytes private claimCall;
    bool public claimSucceeded;
    bytes4 public claimError;

    constructor(bytes memory claimCall_) {
        claimCall = claimCall_;
    }

    receive() external payable {
        (bool ok, bytes memory returned) = msg.sender.call(claimCall);
        claimSucceeded = ok;
        claimError = bytes4(returned);
        (bool sent,) = msg.sender.call{value: msg.value / 2}("");
        require(sent, "refund refused");
    }
}

/// @notice Edges beside the main suite: the ABI by its text, the gas a wallet sends, paths of any
/// length, bitmap packing, ETH that arrives by odd routes, and calls the vault must not have.
contract TimeLockMerkleDropH10EdgesTest is TreeDrop, WalletGas {
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint64 private constant OPEN = 1_798_686_000;
    uint64 private constant CLOSE = 1_798_772_400;

    TimeLockMerkleDropH10 private drop;
    bytes32 private leaf;
    bytes32[] private proof;
    address private alice;
    address payable private treasury;

    function setUp() public {
        alice = makeAddr("alice");
        treasury = payable(makeAddr("treasury"));
        bytes32[] memory leaves = new bytes32[](4);
        for (uint256 i; i < leaves.length; ++i) {
            leaves[i] = _leaf(i, alice);
        }
        leaf = leaves[0];
        proof = _proofOf(leaves, 0);
        drop = _deployWithRoot(_rootOf(leaves));
    }

    // The interface, called by the text of the brief instead of through the contract's own types

    function testClaimMatchesTheBriefByItsText() public {
        vm.warp(OPEN);
        vm.recordLogs();
        vm.prank(alice);
        (bool ok, bytes memory returned) =
            address(drop).call(abi.encodeWithSignature("claim(uint256,bytes32,bytes32[])", 7, leaf, proof));
        assertTrue(ok);
        assertEq(returned.length, 0);

        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(drop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(10)));
        assertEq(logs[0].topics[2], bytes32(uint256(7)));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(alice))));
        assertEq(logs[0].data, abi.encode(leaf, OPEN));

        assertEq(_read(abi.encodeWithSignature("claimRecord(uint256)", 7)), abi.encode(alice, leaf, OPEN));
        assertEq(_read(abi.encodeWithSignature("isClaimed(uint256)", 7)), abi.encode(true));
        assertEq(_read(abi.encodeWithSignature("isClaimed(uint256)", 8)), abi.encode(false));
        assertEq(_read(abi.encodeWithSignature("verifyLeaf(bytes32,bytes32[])", leaf, proof)), abi.encode(true));
        assertEq(_read(abi.encodeWithSignature("isWindowOpen()")), abi.encode(true));
        assertEq(_read(abi.encodeWithSignature("symbol()")), abi.encode("TLMD10"));
        assertEq(_read(abi.encodeWithSignature("totalSupply()")), abi.encode(0));
    }

    function testRefusalsMatchTheBriefByTheirText() public {
        vm.warp(OPEN - 1);
        vm.expectRevert(abi.encodeWithSignature("NotYetUnlocked()"));
        drop.claim(0, leaf, proof);
        vm.warp(OPEN);
        vm.expectRevert(abi.encodeWithSignature("InvalidProof()"));
        drop.claim(0, ~leaf, proof);
        drop.claim(0, leaf, proof);
        vm.expectRevert(abi.encodeWithSignature("AlreadyClaimed()"));
        drop.claim(0, leaf, proof);
        vm.warp(CLOSE);
        vm.expectRevert(abi.encodeWithSignature("DropExpired()"));
        drop.claim(1, leaf, proof);
    }

    /// @dev Nothing to mint, move, pause, upgrade, reconfigure or hand over, not even for the owner.
    function testHasNoTokenPauseUpgradeOrAdminCalls() public {
        bytes[13] memory calls = [
            abi.encodeWithSignature("mint(address,uint256)", OWNER, 1),
            abi.encodeWithSignature("transfer(address,uint256)", OWNER, 0),
            abi.encodeWithSignature("approve(address,uint256)", OWNER, 1),
            abi.encodeWithSignature("pause()"),
            abi.encodeWithSignature("unpause()"),
            abi.encodeWithSignature("upgradeTo(address)", OWNER),
            abi.encodeWithSignature("upgradeToAndCall(address,bytes)", OWNER, ""),
            abi.encodeWithSignature("initialize()"),
            abi.encodeWithSignature("transferOwnership(address)", alice),
            abi.encodeWithSignature("renounceOwnership()"),
            abi.encodeWithSignature("setMerkleRoot(bytes32)", leaf),
            abi.encodeWithSignature("withdraw()"),
            abi.encodeWithSignature("sweep(address)", OWNER)
        ];
        uint64[3] memory times = [OPEN - 1, OPEN, CLOSE];
        for (uint256 t; t < times.length; ++t) {
            vm.warp(times[t]);
            for (uint256 i; i < calls.length; ++i) {
                vm.prank(OWNER);
                (bool ok,) = address(drop).call(calls[i]);
                assertFalse(ok);
            }
        }
    }

    // The gas a wallet sends

    function testClaimDoesTheSameAtAWalletsGas() public {
        vm.warp(OPEN);
        assertSameAtWalletGas(alice, address(drop), abi.encodeCall(drop.claim, (0, leaf, proof)));
        // The check leaves nothing behind.
        assertFalse(drop.isClaimed(0));
    }

    function testSweepDoesTheSameAtAWalletsGas() public {
        vm.warp(CLOSE);
        bytes memory toAccount = abi.encodeCall(drop.sweepAfterExpiry, (treasury));
        assertSameAtWalletGas(OWNER, address(drop), toAccount); // nothing to pay
        vm.deal(address(drop), 1 ether);
        assertSameAtWalletGas(OWNER, address(drop), toAccount);
        BookkeepingRecipient recipient = new BookkeepingRecipient();
        assertSameAtWalletGas(
            OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(address(recipient))))
        );
        assertEq(address(drop).balance, 1 ether);
    }

    /// @dev At any gas limit a sweep either pays in full or reverts with the money still in the vault.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzzSweepNeverHalfWorks(uint256 gasLimit) public {
        gasLimit = bound(gasLimit, 1000, 150_000);
        BookkeepingRecipient recipient = new BookkeepingRecipient();
        vm.warp(CLOSE);
        vm.deal(address(drop), 1 ether);
        bytes memory data = abi.encodeCall(drop.sweepAfterExpiry, (payable(address(recipient))));
        vm.prank(OWNER);
        (bool ok,) = address(drop).call{gas: gasLimit}(data);
        assertEq(recipient.total(), ok ? 1 ether : 0);
        assertEq(address(drop).balance, ok ? 0 : 1 ether);
    }

    // Paths and packing

    /// @dev Any path length, not only that of a small complete tree. One changed bit anywhere is refused.
    function testFuzzPathOfAnyLength(bytes32 start, bytes32 seed, uint256 length, uint256 index, uint256 flip) public {
        length = bound(length, 1, 40);
        bytes32[] memory path = new bytes32[](length);
        bytes32 node = start;
        for (uint256 i; i < length; ++i) {
            path[i] = keccak256(abi.encode(seed, i));
            node = _pair(node, path[i]);
        }
        TimeLockMerkleDropH10 deep = _deployWithRoot(node);
        vm.warp(OPEN);

        path[flip % length] ^= bytes32(1 << (flip >> 248));
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        deep.claim(index, start, path);
        path[flip % length] ^= bytes32(1 << (flip >> 248));
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        deep.claim(index, start ^ bytes32(1 << (flip >> 248)), path);
        assertFalse(deep.isClaimed(index));

        vm.prank(alice);
        deep.claim(index, start, path);
        (address claimant, bytes32 recorded, uint64 claimedAt) = deep.claimRecord(index);
        assertEq(claimant, alice);
        assertEq(recorded, start);
        assertEq(claimedAt, OPEN);
    }

    /// @dev 256 indices share one storage word, and the next index starts another.
    function testClaimedBitsArePacked() public {
        bytes32 word = _slotReadBy(0);
        assertEq(_slotReadBy(1), word);
        assertEq(_slotReadBy(255), word);
        bytes32 next = _slotReadBy(256);
        assertTrue(next != word);
        assertEq(_slotReadBy(511), next);

        vm.warp(OPEN);
        drop.claim(0, leaf, proof);
        drop.claim(3, leaf, proof);
        drop.claim(255, leaf, proof);
        assertEq(uint256(vm.load(address(drop), word)), 1 | (1 << 3) | (1 << 255));
        assertEq(uint256(vm.load(address(drop), next)), 0);
    }

    // ETH

    function testClaimAndSweepRefuseEth() public {
        vm.deal(alice, 1 ether);
        vm.deal(OWNER, 1 ether);
        vm.warp(OPEN);
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 1}(abi.encodeCall(drop.claim, (0, leaf, proof)));
        assertFalse(ok);
        assertFalse(drop.isClaimed(0));
        vm.warp(CLOSE);
        vm.prank(OWNER);
        (ok,) = address(drop).call{value: 1}(abi.encodeCall(drop.sweepAfterExpiry, (treasury)));
        assertFalse(ok);
        assertEq(address(drop).balance, 0);
        // ETH sent along with data the vault does not know is refused, not swallowed.
        vm.prank(alice);
        (ok,) = address(drop).call{value: 1}(hex"deadbeef");
        assertFalse(ok);
        assertEq(address(drop).balance, 0);
    }

    /// @dev ETH waiting at the address before deployment is the owner's to recover like any other.
    function testEthSentBeforeDeploymentIsRecovered() public {
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.deal(predicted, 3 ether);
        TimeLockMerkleDropH10 late = new TimeLockMerkleDropH10();
        assertEq(address(late), predicted);
        assertEq(address(late).balance, 3 ether);
        vm.warp(CLOSE);
        vm.prank(OWNER);
        late.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 3 ether);
    }

    /// @dev A recipient paid at expiry cannot claim in the callback, and what it returns is not lost.
    function testRecipientCannotClaimDuringTheSweepAndRefundsStayRecoverable() public {
        MeddlingRecipient recipient = new MeddlingRecipient(abi.encodeCall(drop.claim, (0, leaf, proof)));
        vm.deal(address(drop), 2 ether);
        vm.warp(CLOSE);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(recipient)));
        assertFalse(recipient.claimSucceeded());
        assertEq(recipient.claimError(), TimeLockMerkleDropH10.DropExpired.selector);
        assertFalse(drop.isClaimed(0));
        assertEq(address(recipient).balance, 1 ether);
        assertEq(address(drop).balance, 1 ether);

        vm.prank(OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    /// @dev Over any caller and any time, money leaves only for the owner and only from expiry on.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzzSweepGate(address caller, bool asOwner, uint256 time, uint96 amount) public {
        if (asOwner) caller = OWNER;
        // A day either side of expiry half of the time, any time at all otherwise.
        time = time % 2 == 0 ? bound(time, CLOSE - 1 days, CLOSE + 1 days) : bound(time, 0, type(uint64).max);
        vm.warp(time);
        vm.deal(address(drop), amount);
        vm.prank(caller);
        (bool ok,) = address(drop).call(abi.encodeCall(drop.sweepAfterExpiry, (treasury)));
        assertEq(ok, caller == OWNER && time >= CLOSE);
        assertEq(treasury.balance, ok ? amount : 0);
        assertEq(address(drop).balance, ok ? 0 : amount);
    }

    function _read(bytes memory data) private view returns (bytes memory returned) {
        bool ok;
        (ok, returned) = address(drop).staticcall(data);
        assertTrue(ok);
    }

    function _slotReadBy(uint256 index) private returns (bytes32) {
        vm.record();
        drop.isClaimed(index);
        (bytes32[] memory reads,) = vm.accesses(address(drop));
        assertEq(reads.length, 1, "one word per lookup");
        return reads[0];
    }
}

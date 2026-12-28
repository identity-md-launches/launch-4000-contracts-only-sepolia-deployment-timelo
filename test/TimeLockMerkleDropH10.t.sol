// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH10} from "../src/TimeLockMerkleDropH10.sol";

contract TimeLockMerkleDropH10Test is Test {
    uint64 private constant OPEN = 1_798_686_000;
    uint64 private constant CLOSE = 1_798_772_400;
    bytes32 private constant ROOT = 0xf4ebe276429b348f4b2eb4e5d3b7d809c5155843057b693f377181bce875988e;

    TimeLockMerkleDropH10 private drop;
    bytes32[] private emptyProof;
    address private alice;
    address private bob;

    function setUp() public {
        drop = new TimeLockMerkleDropH10();
        alice = makeAddr("alice");
        bob = makeAddr("bob");
    }

    function testLaunchParameters() public view {
        assertEq(drop.DROP_HOUR(), 10);
        assertEq(drop.UNLOCK_AT(), OPEN);
        assertEq(drop.EXPIRES_AT(), CLOSE);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 1 days);
        assertEq(drop.MERKLE_ROOT(), ROOT);
        assertEq(drop.owner(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(drop.symbol(), "TLMD10");
        assertEq(drop.totalSupply(), 0);
        _assertUnused(0);
    }

    function testDeploymentDoesNotDependOnTime() public {
        uint64[5] memory times = [uint64(0), OPEN, CLOSE - 1, CLOSE, type(uint64).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            TimeLockMerkleDropH10 deployed = new TimeLockMerkleDropH10();
            assertEq(deployed.owner(), drop.owner());
            assertEq(deployed.isWindowOpen(), times[i] >= OPEN && times[i] < CLOSE);
        }
    }

    function testOneSecondBeforeOpeningRejectsEvenValidProof() public {
        vm.warp(OPEN - 1);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, emptyProof));
        vm.expectRevert(TimeLockMerkleDropH10.NotYetUnlocked.selector);
        drop.claim(0, ROOT, emptyProof);
        vm.expectRevert(TimeLockMerkleDropH10.NotYetUnlocked.selector);
        drop.claim(0, bytes32(0), emptyProof);
        _assertUnused(0);
    }

    function testClaimExactlyAtOpeningEmitsRecordAndLeavesEthUntouched() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(OPEN);
        assertTrue(drop.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH10.DropClaimed(10, 0, alice, ROOT, OPEN);
        vm.prank(alice);
        drop.claim(0, ROOT, emptyProof);
        _assertClaim(0, alice, OPEN);
        assertEq(address(drop).balance, 1 ether);
        assertEq(drop.totalSupply(), 0);
    }

    function testLastSecondSucceedsAndExpiryTakesPriorityOverDuplicateAndProof() public {
        vm.warp(CLOSE - 1);
        assertTrue(drop.isWindowOpen());
        vm.prank(alice);
        drop.claim(255, ROOT, emptyProof);
        _assertClaim(255, alice, CLOSE - 1);

        vm.warp(CLOSE);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, emptyProof));
        vm.expectRevert(TimeLockMerkleDropH10.DropExpired.selector);
        drop.claim(256, ROOT, emptyProof);
        vm.expectRevert(TimeLockMerkleDropH10.DropExpired.selector);
        drop.claim(255, bytes32(0), emptyProof);
        _assertUnused(256);
        _assertClaim(255, alice, CLOSE - 1);
    }

    function testDuplicateCannotReplaceClaimEvenFromDifferentSender() public {
        vm.warp(OPEN);
        vm.prank(alice);
        drop.claim(8, ROOT, emptyProof);

        vm.warp(OPEN + 1);
        vm.startPrank(bob);
        vm.expectRevert(TimeLockMerkleDropH10.AlreadyClaimed.selector);
        drop.claim(8, ROOT, emptyProof);
        vm.expectRevert(TimeLockMerkleDropH10.AlreadyClaimed.selector);
        drop.claim(8, bytes32(0), emptyProof);
        vm.stopPrank();
        _assertClaim(8, alice, OPEN);
    }

    function testInvalidPathDoesNotConsumeIndex() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256("extra sibling");
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(2, ROOT, proof);
        _assertUnused(2);
        drop.claim(2, ROOT, emptyProof);
        _assertClaim(2, address(this), OPEN);
    }

    function testRawLeafIsReusableAcrossIndicesAndCallersAtBitmapEdges() public {
        vm.warp(OPEN);
        uint256[5] memory indices = [uint256(0), 254, 255, 256, type(uint256).max];
        for (uint256 i; i < indices.length; ++i) {
            _assertUnused(indices[i]);
            vm.prank(i % 2 == 0 ? alice : bob);
            drop.claim(indices[i], ROOT, emptyProof);
        }
        for (uint256 i; i < indices.length; ++i) {
            _assertClaim(indices[i], i % 2 == 0 ? alice : bob, OPEN);
        }
        _assertUnused(1);
        _assertUnused(257);
    }

    function testFuzzClaimWindow(uint256 index, uint64 elapsed, address caller) public {
        // Sample a day on either side as well as the entire open window.
        uint64 time = OPEN - 1 days + elapsed % (3 days);
        vm.warp(time);
        assertEq(drop.isWindowOpen(), time >= OPEN && time < CLOSE);
        vm.prank(caller);
        if (time < OPEN) {
            vm.expectRevert(TimeLockMerkleDropH10.NotYetUnlocked.selector);
        } else if (time >= CLOSE) {
            vm.expectRevert(TimeLockMerkleDropH10.DropExpired.selector);
        }
        drop.claim(index, ROOT, emptyProof);

        if (time >= OPEN && time < CLOSE) {
            _assertClaim(index, caller, time);
            _assertUnused(index ^ 1);
            _assertUnused(index ^ 256);
        } else {
            _assertUnused(index);
        }
    }

    function testFuzzWrongLeafWithEmptyPath(uint256 index, bytes32 leaf) public {
        vm.assume(leaf != ROOT);
        vm.warp(OPEN);
        assertFalse(drop.verifyLeaf(leaf, emptyProof));
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(index, leaf, emptyProof);
        _assertUnused(index);
    }

    function _assertUnused(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expectedCaller, uint64 expectedTime) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expectedCaller);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, expectedTime);
    }
}

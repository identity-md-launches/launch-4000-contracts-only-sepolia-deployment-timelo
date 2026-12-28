// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH10} from "../../src/TimeLockMerkleDropH10.sol";
import {TreeDrop} from "./TreeDrop.sol";

/// @dev Refuses every payment.
contract RefusingRecipient {
    receive() external payable {
        revert("no thanks");
    }
}

/// @notice Drives one vault with random callers, indices, paths, deposits and sweeps while time only
/// moves forward, and keeps an independent model of what the vault should hold and remember.
/// @dev Nothing here may revert: forge discards a reverted handler call together with whatever it
/// noticed. Calls to the vault are therefore low level, and the first surprise is kept in `surprise`
/// for an invariant to read.
contract DropHandler is TreeDrop {
    uint256 public constant OPEN = 1_798_686_000;
    uint256 public constant CLOSE = 1_798_772_400;
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 private constant MEMBERS = 8;

    struct Expected {
        address claimant;
        bytes32 leaf;
        uint256 claimedAt;
    }

    TimeLockMerkleDropH10 public immutable drop;
    /// @dev The time of the next call. Kept here so it does not depend on how forge carries vm.warp over.
    uint256 public time = OPEN - 2 hours;

    bytes32 private _root;
    bytes32[] private _leaves;
    bytes32[][] private _proofs;
    uint256[] private _indices;
    address[] private _actors;
    address payable[] private _recipients;
    address public immutable refusing;

    mapping(uint256 index => Expected) private _expected;
    uint256 public claims;
    uint256 public received;
    uint256 public swept;
    string public surprise;

    // What the random calls reached, for the scripted test that proves this handler is not idle.
    uint256 public earlyRejections;
    uint256 public lateRejections;
    uint256 public duplicateRejections;
    uint256 public proofRejections;
    uint256 public earlySweepRejections;
    uint256 public strangerRejections;
    uint256 public failedPayments;

    constructor() {
        _actors = [makeAddr("alice"), makeAddr("bob"), makeAddr("mallory"), OWNER];
        for (uint256 i; i < MEMBERS; ++i) {
            _leaves.push(_leaf(i, _actors[i % _actors.length]));
        }
        for (uint256 i; i < MEMBERS; ++i) {
            _proofs.push(_proofOf(_leaves, i));
        }
        _root = _rootOf(_leaves);
        drop = _deployWithRoot(_root);
        // Both sides of each bitmap word boundary, and both ends of the index space.
        _indices = [0, 1, 254, 255, 256, 257, 511, 512, 1 << 255, type(uint256).max - 1, type(uint256).max];
        refusing = address(new RefusingRecipient());
        _recipients = [
            payable(makeAddr("treasury")),
            payable(makeAddr("second treasury")),
            payable(refusing),
            payable(address(0)),
            payable(address(drop))
        ];
    }

    // Actions

    /// @dev Mostly small steps, so that a sequence spends many calls inside the window.
    function wait_(uint256 step) external {
        time += bound(step, 0, 30 minutes);
    }

    /// @dev Lands exactly on the next of the four seconds where the rules change.
    function waitForEdge(uint256 seed) external {
        if (seed % 4 != 0) return;
        uint256[4] memory edges = [OPEN - 1, OPEN, CLOSE - 1, CLOSE];
        for (uint256 i; i < edges.length; ++i) {
            if (edges[i] > time) {
                time = edges[i];
                return;
            }
        }
    }

    function claimWithValidPath(uint256 actor, uint256 index, uint256 member) external {
        member %= MEMBERS;
        _claim(actor, index, _leaves[member], _proofs[member], true);
    }

    function claimWithWrongPath(uint256 actor, uint256 index, uint256 member, uint256 level) external {
        member %= MEMBERS;
        bytes32[] memory proof = _proofs[member];
        proof[level % proof.length] ^= bytes32(uint256(1));
        _claim(actor, index, _leaves[member], proof, false);
    }

    function claimWithRootAndNoPath(uint256 actor, uint256 index) external {
        _claim(actor, index, _root, new bytes32[](0), false);
    }

    function deposit(uint256 actor, uint96 amount) external {
        vm.warp(time);
        address from = _actors[actor % _actors.length];
        vm.deal(from, amount);
        vm.prank(from);
        (bool ok,) = address(drop).call{value: amount}("");
        _expect(ok, "a plain ETH transfer was refused");
        if (ok) received += amount;
    }

    /// @dev ETH that arrives without running the vault's code, as a block reward or a selfdestruct does.
    function forceEth(uint96 amount) external {
        vm.deal(address(drop), address(drop).balance + amount);
        received += amount;
    }

    function sweepAsOwner(uint256 recipient) external {
        address payable to = _recipients[recipient % _recipients.length];
        uint256 held = received - swept;
        (bool ok, bytes4 reason) = _sweep(OWNER, to);
        if (time < CLOSE) {
            _expect(!ok && reason == bytes4(keccak256("NotExpired()")), "sweep before expiry");
            ++earlySweepRejections;
        } else if (to == address(0) || to == address(drop)) {
            _expect(!ok, "sweep to the zero address or the vault itself");
        } else if (held != 0 && to == refusing) {
            _expect(!ok, "a refused payment was reported as paid");
            ++failedPayments;
        } else {
            _expect(ok, "the owner could not sweep after expiry");
            if (ok) swept += held;
        }
    }

    function sweepAsStranger(uint256 actor, uint256 recipient) external {
        // Every actor but the owner, who is last.
        address caller = _actors[actor % (_actors.length - 1)];
        (bool ok,) = _sweep(caller, _recipients[recipient % _recipients.length]);
        _expect(!ok, "a stranger swept the vault");
        ++strangerRejections;
    }

    // The model, for the invariants

    function indices() external view returns (uint256[] memory) {
        return _indices;
    }

    function expected(uint256 index) external view returns (Expected memory) {
        return _expected[index];
    }

    /// @dev Everything the possible recipients hold. None of them gets ETH any other way.
    function paidOut() external view returns (uint256) {
        return _recipients[0].balance + _recipients[1].balance + refusing.balance;
    }

    // Internals

    function _claim(uint256 actor, uint256 seed, bytes32 leaf, bytes32[] memory proof, bool valid) private {
        vm.warp(time);
        uint256 index = _indices[seed % _indices.length];
        address caller = _actors[actor % _actors.length];
        bytes4 wanted;
        if (time < OPEN) {
            wanted = bytes4(keccak256("NotYetUnlocked()"));
            ++earlyRejections;
        } else if (time >= CLOSE) {
            wanted = bytes4(keccak256("DropExpired()"));
            ++lateRejections;
        } else if (_expected[index].claimedAt != 0) {
            wanted = bytes4(keccak256("AlreadyClaimed()"));
            ++duplicateRejections;
        } else if (!valid) {
            wanted = bytes4(keccak256("InvalidProof()"));
            ++proofRejections;
        }

        vm.prank(caller);
        (bool ok, bytes memory returned) = address(drop).call(abi.encodeCall(drop.claim, (index, leaf, proof)));
        if (wanted != 0) {
            _expect(!ok && bytes4(returned) == wanted, "a claim was not refused for the reason the brief orders");
            return;
        }
        _expect(ok, "a valid claim was refused");
        _expected[index] = Expected(caller, leaf, time);
        ++claims;
    }

    function _sweep(address caller, address payable to) private returns (bool ok, bytes4 reason) {
        vm.warp(time);
        bytes memory returned;
        vm.prank(caller);
        (ok, returned) = address(drop).call(abi.encodeCall(drop.sweepAfterExpiry, (to)));
        reason = bytes4(returned);
    }

    function _expect(bool condition, string memory message) private {
        if (!condition && bytes(surprise).length == 0) surprise = message;
    }
}

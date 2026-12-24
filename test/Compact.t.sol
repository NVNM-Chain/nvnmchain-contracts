// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

import {Vm} from "forge-std/Vm.sol";
import {Anchoring} from "../src/Anchoring.sol";
import {IAnchoring} from "../src/IAnchoring.sol";
import {AnchoringFixture} from "./support/AnchoringFixture.sol";

/// Registries that keep one word a record.
contract CompactTest is AnchoringFixture {
    // `_compactNext`, `_compactRecord` and `_compactSince` in `layout/anchoring.json`.
    uint256 internal constant COMPACT_NEXT = 12;
    uint256 internal constant COMPACT_RECORD = 13;
    uint256 internal constant COMPACT_SINCE = 14;

    address internal constant SERVED = address(uint160(uint256(keccak256("nvnm.anchoring.served"))));

    string internal constant CITE = "1 C.C.A. 144";
    string internal constant OTHER = "1 C.C.A. 326";
    string internal constant ELSEWHERE = "compact registry: read the latest by checksum, the rest from RecordData";

    // The compact registry comes first, so the unfiltered page has to pass it.
    uint64 internal compact;
    uint64 internal plain;

    function setUp() public override {
        super.setUp();
        compact = _registry();
        plain = _registry();
        _as(alice);
        anchoring.setCompact(compact);
    }

    function test_only_its_admin_makes_an_empty_registry_compact() public {
        uint64 id = _registry();
        _as(alice);
        anchoring.grantRole(id, "", bob, "editor");
        _as(bob);
        vm.expectRevert("unauthorized");
        anchoring.setCompact(id);

        vm.roll(123);
        vm.expectEmit(address(anchoring));
        emit Anchoring.SetCompact(alice, id);
        _as(alice);
        anchoring.setCompact(id);
        // The block of the first one, in `setUp`.
        assertEq(uint256(vm.load(address(anchoring), bytes32(COMPACT_SINCE))), 1);

        // Set again, its ids would start over.
        _add(id, CITE);
        _as(alice);
        vm.expectRevert("registry is compact");
        anchoring.setCompact(id);

        _add(plain, CITE);
        _as(alice);
        vm.expectRevert("registry has records");
        anchoring.setCompact(plain);
        _as(alice);
        vm.expectRevert("registry does not exist");
        anchoring.setCompact(99);
    }

    /// Its first record too: `setCompact` created the registry's count.
    function test_a_compact_record_creates_one_slot() public {
        _add(plain, OTHER);

        vm.startStateDiffRecording();
        _add(compact, CITE);
        assertEq(_created(vm.stopAndReturnStateDiff()), 1);

        vm.startStateDiffRecording();
        _add(plain, CITE);
        assertGt(_created(vm.stopAndReturnStateDiff()), 10, "an ordinary record keeps its content");
    }

    function test_a_compact_record_is_found_by_its_checksum() public {
        IAnchoring.Record memory sent = _record(compact, CITE);
        vm.expectEmit(address(anchoring));
        emit IAnchoring.AddRecord(alice, compact, 1, 1, CITE);
        vm.expectEmit(address(anchoring));
        emit Anchoring.RecordData(
            compact, keccak256(bytes(CITE)), 1, 1, CITE, sent.uri, sent.checksumAlgo, sent.metadata, sent.status
        );
        assertEq(_add(compact, CITE), 1);

        IAnchoring.Record memory got = _find(compact, CITE, 0, 0)[0];
        assertEq(got.checksum, CITE);
        assertEq(got.timestamp, "2025-09-09 00:00:00 +0000 UTC");
        assertEq(got.recordId, 1);
        assertEq(got.index, 1);
        assertTrue(got.isLatest);
        assertEq(got.registryId, compact);
        assertEq(string.concat(got.uri, got.checksumAlgo, got.metadata, got.status), "");

        vm.expectRevert("record does not exist");
        _find(compact, "925 F.3d 1339", 0, 0);
        (uint64 recordId, uint64 index,,,) = anchoring.compactRecord(compact, "925 F.3d 1339");
        assertEq(recordId + index, 0);
    }

    function test_a_version_replaces_the_word() public {
        _add(compact, CITE);
        assertEq(_add(compact, OTHER), 2, "another checksum is another record");

        vm.warp(AT + 60);
        vm.roll(200);
        IAnchoring.Record memory next = _record(compact, CITE);
        next.status = "Superseded";
        vm.expectEmit(address(anchoring));
        emit IAnchoring.AddRecord(alice, compact, 1, 2, CITE);
        _as(alice);
        assertEq(anchoring.addRecord(next), 1);

        (uint64 recordId, uint64 index, uint64 timestamp, uint64 blockNumber, bytes16 contentHash) =
            anchoring.compactRecord(compact, CITE);
        assertEq(recordId, 1);
        assertEq(index, 2);
        assertEq(timestamp, AT + 60);
        assertEq(blockNumber, 200);
        assertEq(contentHash, _contentHash(next));

        assertEq(_find(compact, CITE, 0, 2)[0].index, 2);
        vm.expectRevert(bytes(ELSEWHERE));
        _find(compact, CITE, 0, 1);
    }

    function test_every_other_read_is_its_events() public {
        _add(compact, CITE);
        _add(plain, CITE);

        vm.expectRevert(bytes(ELSEWHERE));
        _find(compact, "", 1, 0);
        vm.expectRevert(bytes(ELSEWHERE));
        _find(compact, "", 0, 0);

        // The pages over every registry go on without it.
        IAnchoring.Record[] memory all = _find(0, "", 0, 0);
        assertEq(all.length, 1);
        assertEq(all[0].registryId, plain);
        (all,) = anchoring.records(0, "", 0, 0, _page(1, 0));
        assertEq(all.length, 0, "an offset counts listed records alone");
        all = _find(0, CITE, 0, 0);
        assertEq(all.length, 1);
        assertEq(all[0].registryId, plain);
    }

    /// The node's precompile, as calls the test answers for it.
    function test_a_node_answers_in_its_place() public {
        _add(compact, CITE);
        _add(plain, CITE);
        IAnchoring.Record[] memory full = new IAnchoring.Record[](1);
        full[0] = _record(compact, CITE);
        IAnchoring.PageResponse memory page;
        bytes memory answer = abi.encode(full, page);

        // By id, and for a checksum across registries, which compact ones may hold too.
        vm.mockCall(SERVED, _call(compact, "", 1), answer);
        assertEq(_find(compact, "", 1, 0)[0].metadata, full[0].metadata);
        vm.mockCall(SERVED, _call(0, CITE, 0), answer);
        assertEq(_find(0, CITE, 0, 0)[0].registryId, compact);

        vm.mockCallRevert(
            SERVED, _call(compact, "", 9), abi.encodeWithSignature("Error(string)", "record does not exist")
        );
        vm.expectRevert("record does not exist");
        _find(compact, "", 9, 0);

        // An ordinary registry's call is not offered.
        vm.mockCallRevert(SERVED, _call(plain, "", 1), "offered");
        assertEq(_find(plain, "", 1, 0)[0].registryId, plain);
    }

    /// A status is the event alone, so it creates no slot.
    function test_a_registry_role_sets_a_compact_record_status() public {
        _add(compact, CITE);
        vm.expectEmit(address(anchoring));
        emit IAnchoring.UpdateRecordStatus(alice, compact, 1, 1, "Superseded");
        vm.startStateDiffRecording();
        _as(alice);
        anchoring.updateRecordStatus(compact, 1, 1, "Superseded");
        assertEq(_created(vm.stopAndReturnStateDiff()), 0);

        _as(alice);
        vm.expectRevert("record does not exist");
        anchoring.updateRecordStatus(compact, 2, 1, "Superseded");
    }

    function test_a_record_role_adds_versions_and_sets_no_status() public {
        _as(alice);
        vm.expectRevert("record does not exist in registry");
        anchoring.grantRole(compact, CITE, bob, "editor");

        _add(compact, CITE);
        _as(alice);
        anchoring.grantRole(compact, CITE, bob, "editor");

        _as(bob);
        assertEq(anchoring.addRecord(_record(compact, CITE)), 1);
        _as(bob);
        vm.expectRevert("unauthorized");
        anchoring.addRecord(_record(compact, OTHER));
        _as(bob);
        vm.expectRevert("unauthorized");
        anchoring.updateRecordStatus(compact, 1, 1, "Superseded");
    }

    /// Where a node reads the word, and what is refused past the end of its fields.
    function test_the_word_is_packed_as_the_layout_says() public {
        vm.roll(123);
        _add(compact, CITE);
        bytes32 slot = keccak256(abi.encodePacked(CITE, keccak256(abi.encode(uint256(compact), COMPACT_RECORD))));
        uint256 hash = uint256(uint128(_contentHash(_record(compact, CITE)))) << 128;
        assertEq(uint256(vm.load(address(anchoring), slot)), 1 | 1 << 40 | AT << 56 | 123 << 88 | hash);

        // The last version a record has room for, then the last id a registry has.
        vm.store(address(anchoring), slot, bytes32(uint256(1 | 0xFFFF << 40)));
        _as(alice);
        vm.expectRevert("compact record is full");
        anchoring.addRecord(_record(compact, CITE));
        vm.store(address(anchoring), keccak256(abi.encode(uint256(compact), COMPACT_NEXT)), bytes32(uint256(1 << 40)));
        _as(alice);
        vm.expectRevert("compact record is full");
        anchoring.addRecord(_record(compact, OTHER));
    }

    /// Readers decode these; a changed signature would stop their filters matching.
    function test_the_additions_to_the_abi_are_pinned() public pure {
        assertEq(Anchoring.setCompact.selector, bytes4(0x1331a57a));
        assertEq(Anchoring.compactRecord.selector, bytes4(0xf5048c1e));
        assertEq(
            Anchoring.SetCompact.selector, bytes32(0xf1e588fa5f0e061274b5aa74baef79ee140db3406605452c70937b7ec9cdda4c)
        );
        assertEq(
            Anchoring.RecordData.selector, bytes32(0x286cefd8614fca03bada6995790e39de4336c38998db59e8419be33305e1543c)
        );
    }

    function _registry() private returns (uint64) {
        _as(alice);
        return anchoring.addRegistry("us-ca1", "First Circuit", "{}");
    }

    function _add(uint64 registryId, string memory checksum) private returns (uint64) {
        _as(alice);
        return anchoring.addRecord(_record(registryId, checksum));
    }

    function _find(uint64 registryId, string memory checksum, uint64 recordId, uint64 index)
        private
        view
        returns (IAnchoring.Record[] memory got)
    {
        (got,) = anchoring.records(registryId, checksum, recordId, index, _page(0, 0));
    }

    function _call(uint64 registryId, string memory checksum, uint64 recordId) private pure returns (bytes memory) {
        return abi.encodeCall(IAnchoring.records, (registryId, checksum, recordId, 0, _page(0, 0)));
    }

    function _contentHash(IAnchoring.Record memory record) private pure returns (bytes16) {
        return bytes16(keccak256(abi.encode(record.uri, record.checksumAlgo, record.metadata, record.status)));
    }

    /// The slots a call took from zero.
    function _created(Vm.AccountAccess[] memory accesses) private pure returns (uint256 n) {
        for (uint256 i = 0; i < accesses.length; i++) {
            Vm.StorageAccess[] memory slots = accesses[i].storageAccesses;
            for (uint256 j = 0; j < slots.length; j++) {
                if (slots[j].isWrite && slots[j].previousValue == 0 && slots[j].newValue != 0) n++;
            }
        }
    }
}

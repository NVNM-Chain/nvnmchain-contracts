// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

import {IAnchoring} from "../src/IAnchoring.sol";
import {AnchoringFixture} from "./support/AnchoringFixture.sol";

/// The read half: a registry by id, and the `Registries` cursor.
contract AnchoringQueriesTest is AnchoringFixture {
    function test_a_registry_id_returns_just_that_one() public {
        _registry();
        uint64 id = _registry();
        (IAnchoring.Registry[] memory got, IAnchoring.PageResponse memory page) = anchoring.registries(id, _page(0, 0));
        assertEq(got.length, 1);
        assertEq(got[0].id, id);
        assertEq(page.nextKey.length, 0, "a single lookup has no cursor");
    }

    function test_a_missing_registry_is_not_found() public {
        vm.expectRevert("registry does not exist");
        anchoring.registries(9, _page(0, 0));
    }

    /// The cursor is the next id, 8 bytes big-endian, as the SDK encodes a `uint64` key.
    function test_the_cursor_continues_where_the_page_stopped() public {
        for (uint256 i = 0; i < 5; i++) {
            _registry();
        }

        (IAnchoring.Registry[] memory first, IAnchoring.PageResponse memory page) = anchoring.registries(0, _page(0, 2));
        assertEq(first[0].id, 1);
        assertEq(first[1].id, 2);
        assertEq(page.nextKey, abi.encodePacked(uint64(3)));

        (IAnchoring.Registry[] memory second, IAnchoring.PageResponse memory more) =
            anchoring.registries(0, _cursor(page.nextKey, 2, false));
        assertEq(second[0].id, 3);
        assertEq(second[1].id, 4);
        assertEq(more.nextKey, abi.encodePacked(uint64(5)));

        (IAnchoring.Registry[] memory last, IAnchoring.PageResponse memory end) =
            anchoring.registries(0, _cursor(more.nextKey, 2, false));
        assertEq(last.length, 1);
        assertEq(last[0].id, 5);
        assertEq(end.nextKey.length, 0, "the last page has no cursor");
    }

    function test_registries_can_be_walked_backwards() public {
        for (uint256 i = 0; i < 5; i++) {
            _registry();
        }

        (IAnchoring.Registry[] memory got, IAnchoring.PageResponse memory page) =
            anchoring.registries(0, _cursor("", 2, true));
        assertEq(got[0].id, 5);
        assertEq(got[1].id, 4);
        assertEq(page.nextKey, abi.encodePacked(uint64(3)));

        (IAnchoring.Registry[] memory next,) = anchoring.registries(0, _cursor(page.nextKey, 2, true));
        assertEq(next[0].id, 3);
        assertEq(next[1].id, 2);
    }

    function test_an_offset_and_a_cursor_are_not_both_accepted() public {
        _registry();
        IAnchoring.PageRequest memory both = _cursor(abi.encodePacked(uint64(1)), 2, false);
        both.offset = 1;
        vm.expectRevert("invalid request, either offset or key is expected, got both");
        anchoring.registries(0, both);
    }

    function test_an_offset_past_the_last_registry_is_empty() public {
        _registry();
        (IAnchoring.Registry[] memory got,) = anchoring.registries(0, _page(5, 2));
        assertEq(got.length, 0);
    }

    /// `maxPageLimit`.
    function test_a_limit_over_the_ceiling_is_capped() public {
        for (uint256 i = 0; i < 205; i++) {
            _registry();
        }
        (IAnchoring.Registry[] memory got,) = anchoring.registries(0, _page(0, 1000));
        assertEq(got.length, 200);
    }

    // ---- helpers ----

    function _registry() internal returns (uint64) {
        _as(alice);
        return anchoring.addRegistry("us-ca1", "d", "{}");
    }

    function _cursor(bytes memory key, uint64 limit, bool reverse)
        internal
        pure
        returns (IAnchoring.PageRequest memory)
    {
        return IAnchoring.PageRequest({key: key, offset: 0, limit: limit, countTotal: false, reverse: reverse});
    }
}

# nvnmchain-contracts

Application contracts for NVNM.

## Anchoring

`x/anchoring`'s precompile as a contract with the same ABI, at the same address on Tempo
(`0x…0a00`); `src/Anchoring.sol` lists what a caller sees differently, and `docs/migration.md`
which build runs when, who owns it and what moves from the old chain.

The corpus arrives through the chain repo's dump writer (`x/anchoring/evmlayout`), not
transactions, so `layout/` is an interface: the slot layout, the slots the contract writes for
`test/SeedFixture.t.sol`'s corpus, and what Tempo deploys and places, from `test/Deployment.t.sol`.
`proxy.bin` is runtime only, so placing it also takes slot 11, the owner, and `deployment.json`'s
`implementationSlot` holding `implementation`. That is deployed through `factory` with `salt`, as
its runtime holds the address: anywhere else it answers direct calls and no upgrade returns to it.

`anchoring.init.bin` is the build Tempo pins at T12, so it stays as it is whatever `src/` becomes.
`upgrade.init.bin` is this source's build, which the owner deploys and upgrades to.

A compact registry (`setCompact`) keeps one storage word a record and emits the rest, so its
`records` are read in full only from a tempo node run with `--anchoring.content-index`.

An upgrade must leave every entry of `layout/anchoring.json` where it is: `upgradeToAndCall`
checks only that the new code is UUPS, and `make layout-check` fails on any code change.

## Develop

```sh
forge build
forge test
make layout        # regenerate layout/
make layout-check  # regenerate, and fail if it differs from git
```

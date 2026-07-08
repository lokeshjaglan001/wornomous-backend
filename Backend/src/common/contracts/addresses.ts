import { WORNOMOUSContractName } from './abis.generated';

/**
 * Deployed contract addresses, injected via WORNOMOUS_ADDRESSES_JSON (produced by the Anvil deploy,
 * DeployFullSystem.s.sol). Keyed by the same contract names as WORNOMOUS_ABIS. VaultContracts are
 * per-asset, so vaults are looked up separately by asset, not from this static map.
 */
export type WORNOMOUSAddresses = Partial<Record<WORNOMOUSContractName, `0x${string}`>>;

export function loadAddresses(json: string | undefined): WORNOMOUSAddresses {
  if (!json) return {};
  const parsed = JSON.parse(json) as Record<string, string>;
  const out: WORNOMOUSAddresses = {};
  for (const [k, v] of Object.entries(parsed)) {
    out[k as WORNOMOUSContractName] = v as `0x${string}`;
  }
  return out;
}

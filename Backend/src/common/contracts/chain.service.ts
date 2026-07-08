import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import {
  createPublicClient,
  createWalletClient,
  defineChain,
  http,
  getContract,
  type PublicClient,
  type WalletClient,
  type GetContractReturnType,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { WORNOMOUS_ABIS, WORNOMOUSContractName } from './abis.generated';
import { WORNOMOUSAddresses, loadAddresses } from './addresses';

const ERC20_APPROVE_ABI = [
  { type: 'function', name: 'approve', stateMutability: 'nonpayable', inputs: [{ name: 's', type: 'address' }, { name: 'a', type: 'uint256' }], outputs: [{ type: 'bool' }] },
  { type: 'function', name: 'allowance', stateMutability: 'view', inputs: [{ name: 'o', type: 'address' }, { name: 's', type: 'address' }], outputs: [{ type: 'uint256' }] },
] as const;

/**
 * Single viem entry point for all chain interaction. Public client for reads/event decoding,
 * optional wallet client for the backend's own signed txs (Execution Service).
 * RPC in dev/test points at a local Anvil fork (free). Production RPC is pay-per-call — external
 * to the stack, not a stack choice (see .env.example).
 */
@Injectable()
export class ChainService {
  private readonly logger = new Logger(ChainService.name);
  readonly public: PublicClient;
  readonly wallet?: WalletClient;
  private readonly addresses: WORNOMOUSAddresses;

  constructor(private readonly config: ConfigService) {
    const rpcUrl = config.get<string>('RPC_URL_ETHEREUM', 'http://127.0.0.1:8545');
    const chainId = Number(config.get<string>('CHAIN_ID', '31337'));
    const chain = defineChain({
      id: chainId,
      name: `WORNOMOUS-${chainId}`,
      nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
      rpcUrls: { default: { http: [rpcUrl] } },
    });

    this.public = createPublicClient({ chain, transport: http(rpcUrl) });

    const pk = config.get<string>('BACKEND_PRIVATE_KEY');
    if (pk) {
      this.wallet = createWalletClient({
        account: privateKeyToAccount(pk as `0x${string}`),
        chain,
        transport: http(rpcUrl),
      });
    }

    this.addresses = loadAddresses(config.get<string>('WORNOMOUS_ADDRESSES_JSON'));
  }

  address(name: WORNOMOUSContractName): `0x${string}` {
    const addr = this.addresses[name];
    if (!addr) throw new Error(`No deployed address configured for ${name}`);
    return addr;
  }

  hasAddress(name: WORNOMOUSContractName): boolean {
    return !!this.addresses[name];
  }

  /** Simulate → send → await receipt for a WORNOMOUS contract call. Throws with the revert reason. */
  async write<N extends WORNOMOUSContractName>(
    name: N,
    functionName: string,
    args: unknown[],
    address?: `0x${string}`,
  ): Promise<`0x${string}`> {
    const wallet = this.wallet;
    if (!wallet?.account) throw new Error('Backend signer not configured (BACKEND_PRIVATE_KEY)');
    const { request } = await this.public.simulateContract({
      address: address ?? this.address(name),
      abi: WORNOMOUS_ABIS[name] as any,
      functionName,
      args,
      account: wallet.account,
    });
    const hash = await wallet.writeContract(request as any);
    const receipt = await this.public.waitForTransactionReceipt({ hash });
    if (receipt.status !== 'success') throw new Error(`Transaction reverted: ${hash}`);
    return hash;
  }

  /** Approve `spender` for max uint256 on an ERC20 if not already sufficiently approved. */
  async approveMax(token: `0x${string}`, spender: `0x${string}`) {
    const wallet = this.wallet;
    if (!wallet?.account) throw new Error('Backend signer not configured (BACKEND_PRIVATE_KEY)');
    const MAX = 2n ** 256n - 1n;
    const current = (await this.public.readContract({
      address: token,
      abi: ERC20_APPROVE_ABI,
      functionName: 'allowance',
      args: [wallet.account.address, spender],
    })) as bigint;
    if (current >= MAX / 2n) return;
    const hash = await wallet.writeContract({
      address: token,
      abi: ERC20_APPROVE_ABI,
      functionName: 'approve',
      args: [spender, MAX],
      account: wallet.account,
      chain: wallet.chain,
    });
    await this.public.waitForTransactionReceipt({ hash });
  }

  /** Typed read-only contract handle bound to the public client. */
  read<N extends WORNOMOUSContractName>(
    name: N,
    address?: `0x${string}`,
  ): GetContractReturnType<(typeof WORNOMOUS_ABIS)[N], PublicClient> {
    return getContract({
      address: address ?? this.address(name),
      abi: WORNOMOUS_ABIS[name],
      client: this.public,
    }) as any;
  }
}

import { ChildProcess, spawn, execSync } from 'child_process';
import { createPublicClient, http } from 'viem';
import * as path from 'path';

const CONTRACTS_DIR = path.resolve(__dirname, '../../Contracts');
// Well-known Anvil dev account #0 (deterministic, funded). Test-only.
const ANVIL_ACCOUNT0_PK =
  '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80';

export interface AnvilInstance {
  rpcUrl: string;
  stop: () => void;
}

/** Boot a fresh Anvil node on the given port and wait until it answers. */
export async function startAnvil(port = 8546): Promise<AnvilInstance> {
  // --code-size-limit raised: DeployFullSystem deploys via a single bundling helper contract that
  // exceeds EIP-170's 24KB. Without this, anvil silently rejects it and nothing gets deployed.
  const proc: ChildProcess = spawn(
    'anvil',
    // --gas-limit raised too: the bundling deployer's creation tx exceeds the default 30M block gas.
    ['--silent', '--port', String(port), '--code-size-limit', '300000', '--gas-limit', '3000000000'],
    { stdio: 'ignore' },
  );
  const rpcUrl = `http://127.0.0.1:${port}`;
  const client = createPublicClient({ transport: http(rpcUrl) });

  for (let i = 0; i < 100; i++) {
    try {
      await client.getBlockNumber();
      return { rpcUrl, stop: () => proc.kill('SIGKILL') };
    } catch {
      await new Promise((r) => setTimeout(r, 100));
    }
  }
  proc.kill('SIGKILL');
  throw new Error('Anvil did not start in time');
}

/**
 * Deploy the Stage 1 core stack to a running Anvil via the repo's own forge script
 * (reused, not re-implemented). Returns the contract-name → address map parsed from stdout.
 */
export function deployStage1(rpcUrl: string): Record<string, `0x${string}`> {
  const out = execSync(
    `forge script script/DeployStage1.s.sol --rpc-url ${rpcUrl} --broadcast --private-key ${ANVIL_ACCOUNT0_PK} -vvv`,
    { cwd: CONTRACTS_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  );
  return parseAddresses(out);
}

// Deploy scripts log `console2.log("ContractName:", 0x...)` — key by the (contiguous) label name.
function parseAddresses(stdout: string): Record<string, `0x${string}`> {
  const map: Record<string, `0x${string}`> = {};
  for (const line of stdout.split('\n')) {
    const m = line.match(/([A-Za-z][A-Za-z0-9]+):\s*(0x[0-9a-fA-F]{40})/);
    if (m) map[m[1]] = m[2] as `0x${string}`;
  }
  return map;
}

/**
 * Deploy the ENTIRE WORNOMOUS stack (Stage 1+2+3) to Anvil via the repo's own DeployFullSystem
 * script + a MockEntryPoint. Returns the full contract-name → address map. Used by Prediction,
 * liquidation-risk, and the full-system workflow tests.
 */
export function deployFullSystem(rpcUrl: string): Record<string, `0x${string}`> {
  const entryPoint = forgeCreate(rpcUrl, 'test/mocks/MockEntryPoint.sol:MockEntryPoint');
  // forge script exits non-zero over a spurious code-size warning on the test-util deployer, but
  // the real contracts deploy fine (addresses are logged). Parse stdout regardless of exit code.
  let stdout = '';
  try {
    stdout = execSync(
      `forge script script/DeployFullSystem.s.sol:DeployFullSystem --rpc-url ${rpcUrl} --broadcast --disable-code-size-limit`,
      {
        cwd: CONTRACTS_DIR,
        encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'pipe'],
        env: { ...process.env, ENTRY_POINT: entryPoint, PRIVATE_KEY: ANVIL_ACCOUNT0_PK },
      },
    );
  } catch (e: any) {
    stdout = (e.stdout ?? '') + (e.stderr ?? '');
  }
  const addresses = parseAddresses(stdout);
  if (!addresses.PredictionMarketContract) {
    throw new Error(`DeployFullSystem did not yield a PredictionMarket address:\n${stdout.slice(-2000)}`);
  }
  return addresses;
}

/** Deploy the MockAdapter (real IProtocolAdapter bytecode) with a 1e18-scaled rate. */
export function deployMockAdapter(rpcUrl: string, rate: bigint): `0x${string}` {
  const out = execSync(
    `forge create test/mocks/MockAdapter.sol:MockAdapter --rpc-url ${rpcUrl} ` +
      `--private-key ${ANVIL_ACCOUNT0_PK} --broadcast --json --constructor-args ${rate.toString()}`,
    { cwd: CONTRACTS_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  );
  const block = out.match(/\{[\s\S]*\}/); // --json pretty-prints a multi-line object
  if (!block) throw new Error(`forge create produced no JSON:\n${out}`);
  return JSON.parse(block[0]).deployedTo as `0x${string}`;
}

/** Deploy a MockERC20 (name, symbol, 18 decimals). */
export function deployMockERC20(rpcUrl: string, symbol: string): `0x${string}` {
  const out = execSync(
    `forge create test/mocks/MockERC20.sol:MockERC20 --rpc-url ${rpcUrl} ` +
      `--private-key ${ANVIL_ACCOUNT0_PK} --broadcast --json ` +
      `--constructor-args "${symbol}" "${symbol}" 18`,
    { cwd: CONTRACTS_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  );
  const block = out.match(/\{[\s\S]*\}/);
  if (!block) throw new Error(`forge create produced no JSON:\n${out}`);
  return JSON.parse(block[0]).deployedTo as `0x${string}`;
}

export function mintERC20(rpcUrl: string, token: string, to: string, amount: bigint) {
  execSync(
    `cast send ${token} "mint(address,uint256)" ${to} ${amount.toString()} ` +
      `--rpc-url ${rpcUrl} --private-key ${ANVIL_ACCOUNT0_PK}`,
    { cwd: CONTRACTS_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  );
}

/** Address of Anvil account #0 (the deploy admin / backend signer in tests). */
export const ANVIL_ACCOUNT0_ADDR = '0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266' as const;

/** Register an adapter in the on-chain Registry under a bytes32 protocolId (admin = account #0). */
export function registerAdapter(
  rpcUrl: string,
  registry: string,
  protocolId: string,
  adapter: string,
) {
  execSync(
    `cast send ${registry} "registerAdapter(bytes32,address,uint8)" ${protocolId} ${adapter} 1 ` +
      `--rpc-url ${rpcUrl} --private-key ${ANVIL_ACCOUNT0_PK}`,
    { cwd: CONTRACTS_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  );
}

/** Generic `forge create` → deployed address. args are constructor args (already stringified). */
export function forgeCreate(rpcUrl: string, target: string, args: string[] = []): `0x${string}` {
  const argStr = args.length ? `--constructor-args ${args.join(' ')}` : '';
  const out = execSync(
    `forge create ${target} --rpc-url ${rpcUrl} --private-key ${ANVIL_ACCOUNT0_PK} --broadcast --json ${argStr}`,
    { cwd: CONTRACTS_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  );
  const block = out.match(/\{[\s\S]*\}/);
  if (!block) throw new Error(`forge create produced no JSON:\n${out}`);
  return JSON.parse(block[0]).deployedTo as `0x${string}`;
}

/** Deploy ChainlinkPriceFeed (constructor: accessControl) + a MockAggregatorV3 feed. */
export function deployPriceFeed(rpcUrl: string, accessControl: string): `0x${string}` {
  return forgeCreate(rpcUrl, 'src/adapters/ChainlinkPriceFeed.sol:ChainlinkPriceFeed', [accessControl]);
}

export function deployAggregator(rpcUrl: string, decimals: number, answer: bigint): `0x${string}` {
  return forgeCreate(rpcUrl, 'test/mocks/MockAggregatorV3.sol:MockAggregatorV3', [
    String(decimals),
    answer.toString(),
  ]);
}

/** Point a ChainlinkPriceFeed at an aggregator for a given underlying token (admin = account #0). */
export function setPriceFeed(rpcUrl: string, priceFeed: string, underlying: string, aggregator: string) {
  execSync(
    `cast send ${priceFeed} "setFeed(address,address)" ${underlying} ${aggregator} ` +
      `--rpc-url ${rpcUrl} --private-key ${ANVIL_ACCOUNT0_PK}`,
    { cwd: CONTRACTS_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  );
}

/** Set a MockAdapter's self-reported risk score (for Risk Service tests). */
export function setAdapterRiskScore(rpcUrl: string, adapter: string, score: bigint) {
  execSync(
    `cast send ${adapter} "setRiskScore(uint256)" ${score.toString()} ` +
      `--rpc-url ${rpcUrl} --private-key ${ANVIL_ACCOUNT0_PK}`,
    { cwd: CONTRACTS_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  );
}

/** Advance Anvil's block time by `seconds` and mine a block (to pass on-chain deadlines). */
export function increaseTime(rpcUrl: string, seconds: number) {
  execSync(`cast rpc evm_increaseTime ${seconds} --rpc-url ${rpcUrl}`, { cwd: CONTRACTS_DIR, stdio: 'ignore' });
  execSync(`cast rpc evm_mine --rpc-url ${rpcUrl}`, { cwd: CONTRACTS_DIR, stdio: 'ignore' });
}

export { ANVIL_ACCOUNT0_PK };

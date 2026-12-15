import { readFile } from 'node:fs/promises';
import ethersPackage from 'ethers';
import { address, assertChain, validateSwapExecution } from './user-actions.mjs';

const { ethers } = ethersPackage;
const coreAbi = JSON.parse(await readFile(new URL('../abi/xMETRO.json', import.meta.url)));
const adapterAbi = JSON.parse(await readFile(new URL('../abi/XMetroDeFiAdapter.json', import.meta.url)));
const distributorAbi = JSON.parse(await readFile(new URL('../abi/RewardDistributor.json', import.meta.url)));
const metroDistributorAbi = JSON.parse(await readFile(new URL('../abi/MetroDistributorV1.json', import.meta.url)));
const commissionVaultAbi = JSON.parse(await readFile(new URL('../abi/CommissionVault.json', import.meta.url)));
const tokenAbi = [
  'function allowance(address owner,address spender) view returns (uint256)',
  'function approve(address spender,uint256 amount) returns (bool)'
];

function uniqueAddresses(values) {
  if (!Array.isArray(values)) throw new Error('candidates must be an array');
  return [...new Set(values.map(value => address(value, 'candidate').toLowerCase()))]
    .map(ethers.utils.getAddress);
}

export async function distributeFromOperator(signer, config, amountUsdcBaseUnits) {
  await assertChain(signer, config);
  const distributorAddress = address(config.contracts.RewardDistributor, 'RewardDistributor');
  const usdcAddress = address(config.tokens.TestUSDC ?? config.tokens.USDC, 'USDC');
  const token = new ethers.Contract(usdcAddress, tokenAbi, signer);
  const allowance = await token.allowance(await signer.getAddress(), distributorAddress);
  if (allowance.lt(amountUsdcBaseUnits)) await (await token.approve(distributorAddress, amountUsdcBaseUnits)).wait();
  const distributor = new ethers.Contract(distributorAddress, distributorAbi, signer);
  return (await distributor.distribute(amountUsdcBaseUnits)).wait();
}

export async function distributeExistingBalance(signer, config, amountUsdcBaseUnits) {
  await assertChain(signer, config);
  const distributor = new ethers.Contract(address(config.contracts.RewardDistributor, 'RewardDistributor'), distributorAbi, signer);
  return (await distributor.distributeFromBalance(amountUsdcBaseUnits)).wait();
}

// MetroDistributor V1/V2 replace RewardDistributor once xMETRO and the CommissionVault are rebound to them.
// No approval: distribute pulls from the forwarder and routes USDC the distributor already holds; 0 means no cap.
export async function distributeRevenue(signer, config, maxAmountUsdcBaseUnits = 0) {
  await assertChain(signer, config);
  const distributorAddress = address(config.contracts.MetroDistributor, 'MetroDistributor');
  const distributor = new ethers.Contract(distributorAddress, metroDistributorAbi, signer);
  return (await distributor.distribute(maxAmountUsdcBaseUnits)).wait();
}

export async function readRevenueDistributions(provider, config, fromBlock, toBlock) {
  if (fromBlock > toBlock) throw new Error('fromBlock exceeds toBlock');
  const distributorAddress = address(config.contracts.MetroDistributor, 'MetroDistributor');
  const distributor = new ethers.Contract(distributorAddress, metroDistributorAbi, provider);
  return distributor.queryFilter(distributor.filters.Distributed(), fromBlock, toBlock);
}

// Quote one page using a consistent snapshot. Simulate against current state before returning an unsigned call.
export async function prepareXMetroCommissions(signer, config, candidates, getQuote) {
  await assertChain(signer, config);
  const vault = new ethers.Contract(address(config.contracts.CommissionVault, 'CommissionVault'), commissionVaultAbi, signer);
  const token = address(config.contracts.xMETRO, 'xMETRO');
  const core = new ethers.Contract(token, coreAbi.filter(entry => entry.name === 'METRO'), signer);
  const blockTag = await signer.provider.getBlockNumber();
  const at = { blockTag };
  const [staking, tokenIn, tokenOut, receiver, allowed, minimum, rate, limit] = await Promise.all([
    vault.xMetro(at), vault.usdc(at), core.METRO(at), vault.swapExecutor(at), vault.payoutTokenAllowed(token, at),
    vault.payoutTokenMinAmount(token, at), vault.payoutTokenMinRate(token, at), vault.MAX_BATCH_SIZE(at)
  ]);
  if (staking !== token || tokenIn !== address(config.tokens.TestUSDC ?? config.tokens.USDC, 'USDC')
      || tokenOut !== address(config.contracts.METRO, 'METRO')) throw new Error('Commission vault asset mismatch');
  if (!allowed || rate.isZero() || receiver === ethers.constants.AddressZero) throw new Error('xMETRO conversion disabled');
  if (!Array.isArray(candidates) || candidates.length > limit.toNumber()) throw new Error('Expected one page of codes');

  const codes = [];
  let usdcIn = ethers.constants.Zero;
  for (const code of new Set(candidates)) {
    const key = ethers.utils.id(code);
    const [[payout, cumulative, paid], selection, pending] = await Promise.all([
      vault.getEntitlement(code, at), vault.payoutToken(key, at), vault.pendingPayoutChange(key, at)
    ]);
    const owed = cumulative.sub(paid);
    if (payout === ethers.constants.AddressZero || payout === vault.address || pending.effectiveAt !== 0
        || selection !== token || owed.isZero() || owed.lt(minimum)) continue;
    codes.push(code);
    usdcIn = usdcIn.add(owed);
  }
  if (!codes.length) return null;

  const price = await getQuote({ tokenIn, tokenOut, usdcIn, receiver, blockTag });
  if (!usdcIn.eq(price.usdcIn)) throw new Error('Quote input does not match eligible USDC');
  const quote = { token, usdcIn, minAmountOut: price.minAmountOut, deadline: price.deadline };
  const args = [codes, quote, price.swapData];
  await vault.callStatic.convertEligible(...args);
  const estimatedGas = await vault.estimateGas.convertEligible(...args);
  const transaction = await vault.populateTransaction.convertEligible(...args);
  return { codes, quote, estimatedGas, transaction };
}

export async function eligibleAutoUsers(provider, config, strategyId, candidates) {
  const core = new ethers.Contract(address(config.contracts.xMETRO, 'xMETRO'), coreAbi, provider);
  const adapter = new ethers.Contract(address(config.contracts.XMetroDeFiAdapterProxy, 'Adapter Proxy'), adapterAbi, provider);
  const [info, coreEpoch] = await Promise.all([adapter.strategyInfo(strategyId), core.deFiAdapterEpoch()]);
  if (!info.enabled || !info.autoEnabled) throw new Error('Strategy is not enabled for automatic execution');
  const unique = uniqueAddresses(candidates);
  const filtered = [];
  for (const user of unique) {
    const [preference, pending] = await Promise.all([core.getAutoStrategyPreference(user), core.claimable(user)]);
    if (pending.isZero() || preference.strategyId !== strategyId) continue;
    if (!preference.adapterEpoch.eq(coreEpoch) || !preference.logicEpoch.eq(info.logicEpoch)
        || !preference.domainRevision.eq(info.domainRevision)
        || !preference.strategyRevision.eq(info.strategyRevision)) continue;
    filtered.push(user);
  }
  return filtered;
}

export async function runAutoBatch(signer, config, options) {
  await assertChain(signer, config);
  const {
    strategyId, candidates, minTotalAmountOut, minPerUser = {},
    deadline = 0, executionData = '0x', ethPriceUsdc6,
    gasBufferBps = 12_000, maxGasToRewardBps = 500
  } = options;
  const core = new ethers.Contract(address(config.contracts.xMETRO, 'xMETRO'), coreAbi, signer);
  const users = await eligibleAutoUsers(signer.provider, config, strategyId, candidates);
  if (!users.length) throw new Error('No eligible users with current pending rewards');

  const adapter = new ethers.Contract(address(config.contracts.XMetroDeFiAdapterProxy, 'Adapter Proxy'), adapterAbi, signer.provider);
  const info = await adapter.strategyInfo(strategyId);
  // StrategyKind.AaveV4 is 4; its per-user minima align with this filtered candidate array.
  const minUserAmountsOut = Number(info.kind) === 4
    ? users.map(user => {
        const minimum = ethers.BigNumber.from(minPerUser[user.toLowerCase()] ?? 0);
        if (minimum.isZero()) throw new Error(`Missing Aave V4 minimum for ${user}`);
        return minimum;
      })
    : [];
  const [totalPending] = await core.claimableMany(users);
  await validateSwapExecution(signer.provider, config, strategyId, executionData, totalPending);
  const estimatedGas = await core.estimateGas.executeAutoStrategyBatch(
    strategyId, users, minTotalAmountOut, minUserAmountsOut, deadline, executionData
  );
  const fee = await signer.provider.getFeeData();
  const gasPrice = fee.maxFeePerGas ?? fee.gasPrice;
  if (!gasPrice) throw new Error('Provider did not return a gas price');
  let safeCostUsdc6 = null;
  if (ethPriceUsdc6 !== undefined) {
    // ETH price is passed in USDC base units per ETH, e.g. 2464210000 for $2,464.21.
    safeCostUsdc6 = estimatedGas.mul(gasPrice).mul(ethPriceUsdc6)
      .div(ethers.constants.WeiPerEther).mul(gasBufferBps).div(10_000);
    const allowed = totalPending.mul(maxGasToRewardBps).div(10_000);
    if (safeCostUsdc6.gt(allowed)) {
      return { executed: false, reason: 'gas-to-reward threshold', users, totalPending, estimatedGas, safeCostUsdc6 };
    }
  }
  const tx = await core.executeAutoStrategyBatch(
    strategyId, users, minTotalAmountOut, minUserAmountsOut, deadline, executionData,
    { gasLimit: estimatedGas.mul(120).div(100) }
  );
  return { executed: true, users, totalPending, estimatedGas, safeCostUsdc6, receipt: await tx.wait() };
}

export async function runCompoundBatch(signer, config, candidates, minMetroOut, deadline, swapData) {
  await assertChain(signer, config);
  const core = new ethers.Contract(address(config.contracts.xMETRO, 'xMETRO'), coreAbi, signer);
  const strategyId = ethers.utils.keccak256(ethers.utils.defaultAbiCoder.encode(
    ['uint256', 'bytes32', 'uint8', 'address'],
    [config.chainId, ethers.utils.id('XMETRO_DEFI_STRATEGY_V1'), 1, address(config.contracts.METRO, 'METRO')]
  ));
  const users = await eligibleAutoUsers(signer.provider, config, strategyId, candidates);
  const eligible = [];
  for (const user of users) {
    if (await core.autocompoundEnabled(user) && !(await core.claimable(user)).isZero()) eligible.push(user);
  }
  if (!eligible.length) throw new Error('No eligible compound users');
  const [totalPending] = await core.claimableMany(eligible);
  await validateSwapExecution(signer.provider, config, strategyId, swapData, totalPending);
  await core.callStatic.autocompoundBatch(eligible, minMetroOut, deadline, swapData);
  return (await core.autocompoundBatch(eligible, minMetroOut, deadline, swapData)).wait();
}

export async function readRecentEvents(provider, config, fromBlock, toBlock) {
  if (fromBlock > toBlock) throw new Error('fromBlock exceeds toBlock');
  const core = new ethers.Contract(address(config.contracts.xMETRO, 'xMETRO'), coreAbi, provider);
  const distributor = new ethers.Contract(address(config.contracts.RewardDistributor, 'RewardDistributor'), distributorAbi, provider);
  const [claims, actions, routed] = await Promise.all([
    core.queryFilter(core.filters.RewardClaimed(), fromBlock, toBlock),
    core.queryFilter(core.filters.ClaimAndExecuted(), fromBlock, toBlock),
    distributor.queryFilter(distributor.filters.DistributionRouted(), fromBlock, toBlock)
  ]);
  return { claims, actions, routed };
}

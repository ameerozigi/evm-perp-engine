/**
 * Deployment script for the PerpEngine contract suite.
 *
 * Deployment order matters:
 *   1. CollateralVault (needs USDC address)
 *   2. PositionManager
 *   3. PerpEngine (needs vault + posManager + oracle)
 *   4. LiquidationEngine (needs vault + posManager + oracle)
 *   5. Wire up: vault.setPerpEngine, posManager.setPerpEngine
 *   6. Register engine hot wallet: perpEngine.addEngine(engineAddress)
 *
 * Run:
 *   PRIVATE_KEY=0x... RPC_URL=https://... ENGINE_ADDRESS=0x... npx ts-node scripts/deploy.ts
 */

import { ethers } from "ethers";
import * as fs from "fs";
import * as path from "path";

async function main() {
  const rpcUrl      = process.env.RPC_URL!;
  const privateKey  = process.env.PRIVATE_KEY!;
  const engineAddr  = process.env.ENGINE_ADDRESS!; // hot wallet for settlement signing
  const usdcAddress = process.env.USDC_ADDRESS!;
  const oracleAddress = process.env.ORACLE_ADDRESS!; // Pyth or Chainlink adapter

  if (!rpcUrl || !privateKey || !engineAddr || !usdcAddress || !oracleAddress) {
    console.error("Missing required environment variables");
    process.exit(1);
  }

  const provider = new ethers.JsonRpcProvider(rpcUrl);
  const deployer = new ethers.Wallet(privateKey, provider);

  console.log(`Deploying from: ${deployer.address}`);
  console.log(`Network chainId: ${(await provider.getNetwork()).chainId}`);

  // Load compiled artifacts from Foundry output
  const artifactDir = path.join(__dirname, "../contracts/out");
  const loadArtifact = (name: string) => {
    const raw = fs.readFileSync(path.join(artifactDir, `${name}.sol/${name}.json`), "utf-8");
    return JSON.parse(raw);
  };

  const vaultArtifact    = loadArtifact("CollateralVault");
  const posManArtifact   = loadArtifact("PositionManager");
  const engineArtifact   = loadArtifact("PerpEngine");
  const liqArtifact      = loadArtifact("LiquidationEngine");

  // 1. Deploy CollateralVault
  console.log("\n1. Deploying CollateralVault...");
  const VaultFactory = new ethers.ContractFactory(
    vaultArtifact.abi, vaultArtifact.bytecode.object, deployer
  );
  const vault = await VaultFactory.deploy(usdcAddress, deployer.address);
  await vault.waitForDeployment();
  console.log(`   CollateralVault: ${await vault.getAddress()}`);

  // 2. Deploy PositionManager
  console.log("2. Deploying PositionManager...");
  const PosManFactory = new ethers.ContractFactory(
    posManArtifact.abi, posManArtifact.bytecode.object, deployer
  );
  const posManager = await PosManFactory.deploy(deployer.address);
  await posManager.waitForDeployment();
  console.log(`   PositionManager: ${await posManager.getAddress()}`);

  // 3. Deploy PerpEngine
  console.log("3. Deploying PerpEngine...");
  const EngineFactory = new ethers.ContractFactory(
    engineArtifact.abi, engineArtifact.bytecode.object, deployer
  );
  const perpEngine = await EngineFactory.deploy(
    await vault.getAddress(),
    await posManager.getAddress(),
    oracleAddress,
    deployer.address, // treasury (update before mainnet)
    deployer.address
  );
  await perpEngine.waitForDeployment();
  console.log(`   PerpEngine: ${await perpEngine.getAddress()}`);

  // 4. Deploy LiquidationEngine
  console.log("4. Deploying LiquidationEngine...");
  const LiqFactory = new ethers.ContractFactory(
    liqArtifact.abi, liqArtifact.bytecode.object, deployer
  );
  const liqEngine = await LiqFactory.deploy(
    await vault.getAddress(),
    await posManager.getAddress(),
    oracleAddress,
    deployer.address
  );
  await liqEngine.waitForDeployment();
  console.log(`   LiquidationEngine: ${await liqEngine.getAddress()}`);

  // 5. Wire up contract references
  console.log("\n5. Wiring up contracts...");
  await (vault as any).setPerpEngine(await perpEngine.getAddress());
  await (posManager as any).setPerpEngine(await perpEngine.getAddress());
  console.log("   Vault and PositionManager wired to PerpEngine");

  // 6. Authorize settlement engine
  await (perpEngine as any).addEngine(engineAddr);
  console.log(`   Engine hot wallet authorized: ${engineAddr}`);

  const addresses = {
    collateralVault: await vault.getAddress(),
    positionManager: await posManager.getAddress(),
    perpEngine: await perpEngine.getAddress(),
    liquidationEngine: await liqEngine.getAddress(),
    deployedAt: new Date().toISOString(),
    chainId: (await provider.getNetwork()).chainId.toString(),
  };

  const outPath = path.join(__dirname, "deployments.json");
  fs.writeFileSync(outPath, JSON.stringify(addresses, null, 2));
  console.log(`\nDeployment complete. Addresses saved to ${outPath}`);
  console.log(JSON.stringify(addresses, null, 2));
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});

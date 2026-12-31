// Builds Magnitude's Linux x64 parts with the project's own release code, without its
// deb/rpm/pacman packaging: the PKGBUILD packages what this writes in OUTPUT.
// Copied by the PKGBUILD to packages/release/scripts/build/ of the source tree.
//
//   bun fabriquer.ts moteur OUTPUT       OUTPUT/inference   the inference engine (Rust)
//   bun fabriquer.ts application OUTPUT  OUTPUT/application the desktop app, service and CLI
import { BunContext } from "@effect/platform-bun"
import { IcnInstallationDeclaration } from "@magnitudedev/icn-protocol"
import { ACN_COORDINATION_REVISION } from "@magnitudedev/version"
import { Effect, Schema } from "effect"
import { chmod, copyFile, cp, mkdir, readFile, writeFile } from "node:fs/promises"
import { dirname, join, resolve } from "node:path"
import { buildInferenceBinary } from "../../../../inference/scripts/compile"
import { smokeInstallation } from "../../../../inference/scripts/smoke"
import { hostById } from "../../src/targets"
import { buildAcnBinary } from "./acn"
import { buildCliBinary } from "./cli"
import { run, verifyOwnedLoaderPaths } from "./common"
import { buildDesktopApplication } from "./desktop"
import { desktopBuildEnvironment } from "./desktop-distribution"
import { inferenceArchiveSources } from "./host"
import { renderPacmanInstallScript } from "./linux-maintainer-scripts"

const root = resolve(import.meta.dirname, "../../../..")
const resources = join(root, "packages/release/resources/linux")
const host = hostById("linux-x64-gnu")
const [part, outputArgument] = process.argv.slice(2)
if (!outputArgument) throw new Error("usage: fabriquer.ts moteur|application OUTPUT")
const output = resolve(outputArgument)

const engine = async () => {
  const inference = await buildInferenceBinary({ host, profile: "release", diagnostics: "all" })
  await verifyOwnedLoaderPaths({ host: host.id, executable: inference.binary, runtime: inference.runtimeLibraries })
  const bundle = join(root, "inference/target/catalog-inputs/model-planner-inputs.bundle")
  const installation = join(output, "inference")
  for (const file of inferenceArchiveSources(host, inference, bundle)) {
    const destination = join(installation, file.path)
    await mkdir(dirname(destination), { recursive: true })
    await copyFile(file.source, destination)
    await chmod(destination, file.mode)
  }
  const declaration = join(installation, "installation.json")
  await writeFile(declaration, `${Schema.encodeSync(Schema.parseJson(IcnInstallationDeclaration))({
    schemaVersion: 1, nativeBuild: inference.identity.native_build,
  })}\n`)
  await smokeInstallation(declaration)
  console.log(`engine: ${JSON.stringify(inference.identity)}`)
}

const application = async () => {
  const version = JSON.parse(await readFile(join(root, "packages/launcher/package.json"), "utf8")).version as string
  const cli = await buildCliBinary(host.bunTarget)
  const acn = await buildAcnBinary(host.bunTarget)
  await run(["bun", "run", "build"], {
    cwd: join(root, "desktop"),
    env: await Effect.runPromise(desktopBuildEnvironment(host.id)),
  })
  await chmod(cli, 0o755)
  await chmod(acn, 0o755)
  const applications = await Effect.runPromise(buildDesktopApplication({
    service: acn, cli, outputDirectory: join(output, "electron"), version,
    revision: ACN_COORDINATION_REVISION, target: { platform: "linux", arch: "x64" },
  }).pipe(Effect.provide(BunContext.layer)))
  if (applications.length !== 1) throw new Error("expected exactly one Linux application")
  const destination = join(output, "application")
  await cp(applications[0]!, destination, { recursive: true, verbatimSymlinks: true })
  await writeFile(join(destination, "resources/update-package.json"), JSON.stringify({ format: "pacman" }))
  await copyFile(join(resources, "launch.sh"), join(destination, "launch"))
  await writeFile(join(output, "magnitude.install"), renderPacmanInstallScript(
    await readFile(join(resources, "installation-begin.sh"), "utf8"),
    await readFile(join(resources, "installation-end.sh"), "utf8"),
  ))
}

await mkdir(output, { recursive: true })
if (part === "moteur") await engine()
else if (part === "application") await application()
else throw new Error(`unknown part ${part}`)
process.exit(0)

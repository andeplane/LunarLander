// Shared game data for every host (textures, baked rocks, detail maps,
// pebbles, the LM model), copied from public/ or baked from the web code by
// scripts/bake-*.ts.

import Foundation

// The folder is GameData, not Resources: in an iOS-style (visionOS) bundle a top-level
// "Resources" directory makes codesign reject the bundle ("bundle format unrecognized").
public enum QuietMoonAssets {
    /// URL of a bundled resource file, e.g. `url("rocks.bin")`.
    public static func url(_ name: String) -> URL? {
        Bundle.module.resourceURL?.appendingPathComponent("GameData").appendingPathComponent(name)
    }
}

using System;
using System.IO;
using System.Management.Automation;
using System.Text.RegularExpressions;
using MSCKite.Azure.Platform.Internal.Common;
using MSCKite.Azure.Platform.Internal.Platform;
using MSCKite.Azure.Platform.Models;

namespace MSCKite.Azure.Platform.Commands.Bootstrap
{
    [Cmdlet(VerbsCommon.New, "PlatformConfigStructure", SupportsShouldProcess = true, ConfirmImpact = ConfirmImpact.Low)]
    [OutputType(typeof(PlatformConfigFolderResult))]
    public class NewPlatformConfigStructure : PSCmdlet
    {
        private static readonly string[] SubFolders = { }; // "azure", "entra", "github"

        private const string GlobalConfigFileName = "global-config.jsonc";

        private static readonly string[] PlatformConfigFileNames = { "resource-groups.jsonc", "security-groups.jsonc", "environments.jsonc" };

        private static readonly Regex BranchStrategyPattern = new Regex("(\"branchStrategy\"\\s*:\\s*)\"[^\"]*\"");

        // Matches an empty "kiteVersion" value, capturing everything up to the value so only the quotes are replaced
        private static readonly Regex EmptyKiteVersionPattern = new Regex("(\"kiteVersion\"\\s*:\\s*)\"\"");

        private const string DefaultGlobalConfigTemplate =
@"{
  ""$schema"": ""https://raw.githubusercontent.com/msckite/az-platform-kite/refs/heads/main/schemas/global-config.schema.json"",
  ""templateVersion"": ""1.1.0"",
  ""kiteVersion"": """", // Kite release the pipelines install, e.g. ""1.1.0""; filled in by New-PlatformConfigStructure
  ""tenantId"": """",
  ""subscriptionId"": """",
  ""uniqueId"": """",
  ""serviceShort"": """",
  ""displayName"": """",
  ""location"": ""westeurope"",
  ""regionCode"": ""weu"",
  ""sourceControl"": {
    ""tool"": ""github"",
    ""owner"": """",
    ""repository"": """",
    ""branchStrategy"": ""github"" // Default ""github""
  }
}
";

        [Parameter]
        [ValidateNotNullOrEmpty]
        public string InputFolder { get; set; }

        [Parameter(Position = 0, ValueFromPipelineByPropertyName = true)]
        [ValidateNotNullOrEmpty]
        public string OutputFolder { get; set; } = "config";

        // Sets sourceControl.branchStrategy and leaves the "stg" entries out of the platform files unless it is "release"
        [Parameter]
        [ValidateSet("github", "release")]
        public string BranchStrategy { get; set; }

        // Keeps the "platform" and "platform-plan" entries the platform workflows sign in with; without it they are left out
        [Parameter]
        public SwitchParameter PlatformWorkflow { get; set; }

        // Overwrites an already-initialized configuration folder instead of failing
        [Parameter]
        public SwitchParameter Force { get; set; }

        // Scaffolds the standard platform configuration folder structure (global-config.jsonc plus azure/devops/entra/github subfolders)
        protected override void ProcessRecord()
        {
            var configRootPath = GetUnresolvedProviderPathFromPSPath(OutputFolder);
            var hasInputFolder = !string.IsNullOrWhiteSpace(InputFolder);

            string sourceGlobalSettingsPath = null;
            var globalConfigPath = System.IO.Path.Combine(configRootPath, GlobalConfigFileName);

            if (hasInputFolder)
            {
                var resolvedInputFolder = GetUnresolvedProviderPathFromPSPath(InputFolder);
                sourceGlobalSettingsPath = System.IO.Path.Combine(resolvedInputFolder, "global-config.jsonc");
            }

            var alreadyInitialized = Directory.Exists(configRootPath) &&
                (File.Exists(globalConfigPath) || Array.Exists(SubFolders, folder => Directory.Exists(System.IO.Path.Combine(configRootPath, folder))));

            if (alreadyInitialized && !Force.IsPresent)
            {
                ThrowTerminatingError(new ErrorRecord(
                    new InvalidOperationException($"'{configRootPath}' already contains a platform configuration structure. Use -Force to overwrite it."),
                    "PlatformConfigFolderAlreadyInitialized",
                    ErrorCategory.ResourceExists,
                    configRootPath));
                return;
            }

            if (!ShouldProcess(configRootPath, "Create platform configuration folder"))
            {
                return;
            }

            var result = new PlatformConfigFolderResult { ConfigRootPath = configRootPath };

            try
            {
                if (hasInputFolder && !File.Exists(sourceGlobalSettingsPath))
                {
                    ThrowTerminatingError(new ErrorRecord(
                        new FileNotFoundException($"Could not find 'global-config.jsonc' in '{InputFolder}'.", sourceGlobalSettingsPath),
                        "PlatformConfigSourceFileNotFound",
                        ErrorCategory.ObjectNotFound,
                        sourceGlobalSettingsPath));
                    return;
                }

                if (!Directory.Exists(configRootPath))
                {
                    Directory.CreateDirectory(configRootPath);
                    WriteVerbose($"Created folder '{configRootPath}'.");
                    result.CreatedFolders.Add(configRootPath);
                }

                foreach (var subFolder in SubFolders)
                {
                    var subFolderPath = System.IO.Path.Combine(configRootPath, subFolder);
                    if (Directory.Exists(subFolderPath))
                    {
                        continue;
                    }

                    Directory.CreateDirectory(subFolderPath);
                    WriteVerbose($"Created folder '{subFolderPath}'.");
                    result.CreatedFolders.Add(subFolderPath);
                }

                var globalConfigContent = hasInputFolder ? File.ReadAllText(sourceGlobalSettingsPath) : DefaultGlobalConfigTemplate;

                // Pin the new repository to the Kite release that scaffolded it, unless the template already names one
                var kiteVersion = ModuleVersionHelper.GetKiteVersion(MyInvocation.MyCommand.Module);
                if (kiteVersion != null && EmptyKiteVersionPattern.IsMatch(globalConfigContent))
                {
                    globalConfigContent = EmptyKiteVersionPattern.Replace(globalConfigContent, "${1}\"" + kiteVersion + "\"", 1);
                    WriteVerbose($"Pinned 'kiteVersion' to '{kiteVersion}'.");
                }

                // Validate against the schema of the same release instead of main (a no-op for templates Get-PlatformTemplate already pinned)
                if (kiteVersion != null)
                {
                    globalConfigContent = SchemaUrlHelper.PinToTag(globalConfigContent, $"v{kiteVersion}");
                }

                if (!string.IsNullOrWhiteSpace(BranchStrategy))
                {
                    globalConfigContent = BranchStrategyPattern.Replace(globalConfigContent, "${1}\"" + BranchStrategy + "\"", 1);
                }

                File.WriteAllText(globalConfigPath, globalConfigContent);
                WriteVerbose(hasInputFolder
                    ? $"Copied '{sourceGlobalSettingsPath}' to '{globalConfigPath}'."
                    : $"Created configuration file '{globalConfigPath}'.");

                result.GlobalConfigPath = globalConfigPath;

                if (hasInputFolder)
                {
                    CopyPlatformConfig(GetUnresolvedProviderPathFromPSPath(InputFolder), configRootPath, ResolveBranchStrategy(globalConfigContent), result);
                }

                result.Success = true;
            }
            catch (Exception ex) when (ex is UnauthorizedAccessException || ex is IOException)
            {
                ThrowTerminatingError(new ErrorRecord(
                    new InvalidOperationException($"Failed to create platform configuration folder at '{configRootPath}': {ex.Message}", ex),
                    "PlatformConfigFolderCreateFailed",
                    ErrorCategory.WriteError,
                    configRootPath));
                return;
            }

            WriteObject(result);
        }

        // The branch strategy of the scaffolded global-config.jsonc, "github" when it names none
        private static string ResolveBranchStrategy(string globalConfigContent)
        {
            var match = Regex.Match(globalConfigContent, "\"branchStrategy\"\\s*:\\s*\"([^\"]*)\"");
            return match.Success && !string.IsNullOrWhiteSpace(match.Groups[1].Value) ? match.Groups[1].Value : "github";
        }

        // Copies the platform files of the input folder without the entries this setup does not use; nothing happens when the folder has none
        private void CopyPlatformConfig(string inputFolder, string configRootPath, string branchStrategy, PlatformConfigFolderResult result)
        {
            var sourceFolder = System.IO.Path.Combine(inputFolder, "platform");
            if (!Directory.Exists(sourceFolder))
            {
                return;
            }

            var destinationFolder = System.IO.Path.Combine(configRootPath, "platform");
            var excludedCodes = PlatformConfigTrimmer.GetExcludedCodes(branchStrategy, PlatformWorkflow.IsPresent);

            foreach (var fileName in PlatformConfigFileNames)
            {
                var sourcePath = System.IO.Path.Combine(sourceFolder, fileName);
                if (!File.Exists(sourcePath))
                {
                    continue;
                }

                Directory.CreateDirectory(destinationFolder);
                var destinationPath = System.IO.Path.Combine(destinationFolder, fileName);
                File.WriteAllText(destinationPath, PlatformConfigTrimmer.RemoveEntries(File.ReadAllText(sourcePath), excludedCodes));
                WriteVerbose($"Copied '{sourcePath}' to '{destinationPath}' without the entries for: {string.Join(", ", excludedCodes)}.");
                result.PlatformConfigPaths.Add(destinationPath);
            }
        }
    }
}

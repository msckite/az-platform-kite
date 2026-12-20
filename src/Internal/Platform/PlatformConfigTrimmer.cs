using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;

namespace MSCKite.Azure.Platform.Internal.Platform
{
    // Removes the entries of a platform config file that a setup does not use, and keeps every comment of the entries that remain
    internal static class PlatformConfigTrimmer
    {
        private const string PlatformCode = "platform";

        private static readonly JsonDocumentOptions DocumentOptions = new JsonDocumentOptions
        {
            CommentHandling = JsonCommentHandling.Skip,
            AllowTrailingCommas = true
        };

        // Environment and resource group codes a setup leaves out: "stg" exists only in Release Flow, and the platform
        // entries only exist when the platform workflows run the platform
        internal static HashSet<string> GetExcludedCodes(string branchStrategy, bool includePlatformWorkflow)
        {
            var codes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            if (!string.Equals(branchStrategy, "release", StringComparison.OrdinalIgnoreCase))
            {
                codes.Add("stg");
            }

            if (!includePlatformWorkflow)
            {
                codes.Add(PlatformCode);
            }

            return codes;
        }

        // Removes every object that is an array element and names an excluded code as its "environmentCode", "type" or "resourceGroupType"
        internal static string RemoveEntries(string content, ISet<string> excludedCodes)
        {
            if (excludedCodes.Count == 0)
            {
                return content;
            }

            var spans = FindArrayElementObjects(content)
                .Where(span => NamesExcludedCode(content.Substring(span.Start, span.End - span.Start), excludedCodes))
                .ToList();

            // An entry inside another removed entry goes with it
            var outermost = spans
                .Where(span => !spans.Any(other => other.Start < span.Start && span.End <= other.End))
                .OrderByDescending(span => span.Start);

            // Edit from the end, so the positions of the entries still to remove stay valid
            var result = content;
            foreach (var span in outermost)
            {
                result = RemoveSpan(result, span.Start, span.End);
            }

            return result;
        }

        private static bool NamesExcludedCode(string objectText, ISet<string> excludedCodes)
        {
            using (var document = JsonDocument.Parse(objectText, DocumentOptions))
            {
                foreach (var propertyName in new[] { "environmentCode", "type", "resourceGroupType" })
                {
                    if (document.RootElement.TryGetProperty(propertyName, out var value) &&
                        value.ValueKind == JsonValueKind.String &&
                        excludedCodes.Contains(value.GetString()))
                    {
                        return true;
                    }
                }
            }

            return false;
        }

        // Deletes the object, one comma next to it, and the line it leaves empty
        private static string RemoveSpan(string content, int start, int end)
        {
            var after = SkipWhitespace(content, end);
            if (after < content.Length && content[after] == ',')
            {
                end = after + 1;
            }
            else
            {
                var before = start - 1;
                while (before >= 0 && char.IsWhiteSpace(content[before]))
                {
                    before--;
                }

                if (before >= 0 && content[before] == ',')
                {
                    start = before;
                }
            }

            var lineStart = start;
            while (lineStart > 0 && (content[lineStart - 1] == ' ' || content[lineStart - 1] == '\t'))
            {
                lineStart--;
            }

            var lineEnd = end;
            while (lineEnd < content.Length && (content[lineEnd] == ' ' || content[lineEnd] == '\t'))
            {
                lineEnd++;
            }

            var startsLine = lineStart == 0 || content[lineStart - 1] == '\n';
            if (startsLine && lineEnd < content.Length && (content[lineEnd] == '\n' || content[lineEnd] == '\r'))
            {
                start = lineStart;
                end = content[lineEnd] == '\r' && lineEnd + 1 < content.Length && content[lineEnd + 1] == '\n' ? lineEnd + 2 : lineEnd + 1;
            }

            return content.Remove(start, end - start);
        }

        private static int SkipWhitespace(string content, int index)
        {
            while (index < content.Length && char.IsWhiteSpace(content[index]))
            {
                index++;
            }

            return index;
        }

        // Finds the span of every object that is a direct element of an array, at any depth, skipping strings and comments
        private static List<Span> FindArrayElementObjects(string content)
        {
            var spans = new List<Span>();
            var containers = new Stack<Container>();

            for (var i = 0; i < content.Length; i++)
            {
                var c = content[i];

                if (c == '"')
                {
                    i = SkipString(content, i);
                }
                else if (c == '/' && i + 1 < content.Length && content[i + 1] == '/')
                {
                    while (i < content.Length && content[i] != '\n')
                    {
                        i++;
                    }
                }
                else if (c == '/' && i + 1 < content.Length && content[i + 1] == '*')
                {
                    var close = content.IndexOf("*/", i + 2, StringComparison.Ordinal);
                    i = close < 0 ? content.Length : close + 1;
                }
                else if (c == '[')
                {
                    containers.Push(new Container { IsArray = true, Start = i });
                }
                else if (c == '{')
                {
                    containers.Push(new Container
                    {
                        IsArray = false,
                        Start = i,
                        IsArrayElement = containers.Count > 0 && containers.Peek().IsArray
                    });
                }
                else if (c == ']' || c == '}')
                {
                    if (containers.Count == 0)
                    {
                        throw new FormatException("The configuration has unbalanced brackets.");
                    }

                    var container = containers.Pop();
                    if (container.IsArrayElement)
                    {
                        spans.Add(new Span { Start = container.Start, End = i + 1 });
                    }
                }
            }

            if (containers.Count != 0)
            {
                throw new FormatException("The configuration has unbalanced brackets.");
            }

            return spans;
        }

        private static int SkipString(string content, int index)
        {
            for (var i = index + 1; i < content.Length; i++)
            {
                if (content[i] == '\\')
                {
                    i++;
                }
                else if (content[i] == '"')
                {
                    return i;
                }
            }

            return content.Length;
        }

        private sealed class Container
        {
            internal bool IsArray { get; set; }

            internal bool IsArrayElement { get; set; }

            internal int Start { get; set; }
        }

        private struct Span
        {
            internal int Start { get; set; }

            internal int End { get; set; }
        }
    }
}

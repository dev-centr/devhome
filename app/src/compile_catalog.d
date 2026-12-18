/// Compile Stack Advisor KDL catalog to JSON (for web bundle / validation).
module compile_catalog;

import std.file : write, exists;
import std.stdio;
import std.path : buildPath, dirName;
import modules.toolchain_advisor.sdl_parser;
import modules.toolchain_advisor.model;

int main(string[] args)
{
    string defaultKdl = buildPath("..", "..", "stack-advisor", "catalog", "advisor.kdl");
    string defaultSdl = buildPath("..", "..", "stack-advisor", "catalog", "advisor.sdl");
    string catalogPath = args.length > 1 ? args[1] : (exists(defaultKdl) ? defaultKdl : defaultSdl);
    string outPath = args.length > 2 ? args[2] : buildPath(dirName(catalogPath), "advisor.json");

    if (!exists(catalogPath))
    {
        stderr.writeln("Catalog not found: ", catalogPath);
        return 1;
    }

    auto catalog = loadAdvisorCatalogFromKdl(catalogPath);
    if (catalog.steps.length == 0)
    {
        stderr.writeln("No steps parsed from ", catalogPath);
        return 1;
    }

    write(outPath, advisorCatalogToJson(catalog));
    writeln("Wrote ", outPath, " (", catalog.steps.length, " steps, ", catalog.recommendations.length, " rules)");
    return 0;
}

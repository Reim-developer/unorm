const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const enable_nfkc = b.option(bool, "nfkc", "Include NFKC/NFKD compatibility tables") orelse true;
    const enable_segmentation = b.option(bool, "segmentation", "Include UAX #29 word/sentence and UAX #14 line segmentation") orelse true;
    const enable_case_folding = b.option(bool, "case-folding", "Include case folding tables") orelse true;
    const enable_case_mapping = b.option(bool, "case-mapping", "Include case mapping tables") orelse true;
    const enable_collation = b.option(bool, "collation", "Include UCA collation tables") orelse true;
    const enable_idna = b.option(bool, "idna", "Include UTS #46 IDNA tables") orelse true;

    const options = b.addOptions();
    options.addOption(bool, "enable_nfkc", enable_nfkc);
    options.addOption(bool, "enable_segmentation", enable_segmentation);
    options.addOption(bool, "enable_case_folding", enable_case_folding);
    options.addOption(bool, "enable_case_mapping", enable_case_mapping);
    options.addOption(bool, "enable_collation", enable_collation);
    options.addOption(bool, "enable_idna", enable_idna);

    // Code generation: UCD data files -> tables.zig.
    const gen = b.addExecutable(.{
        .name = "gen_tables",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/gen_tables.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseFast,
        }),
    });
    const gen_run = b.addRunArtifact(gen);
    gen_run.addDirectoryArg(b.path("data/ucd"));
    const tables_file = gen_run.addOutputFileArg("tables.zig");
    gen_run.addArg(if (enable_nfkc) "--nfkc" else "--no-nfkc");
    gen_run.addArg(if (enable_segmentation) "--segmentation" else "--no-segmentation");
    gen_run.addArg(if (enable_case_folding) "--case-folding" else "--no-case-folding");
    gen_run.addArg(if (enable_case_mapping) "--case-mapping" else "--no-case-mapping");
    gen_run.addArg(if (enable_collation) "--collation" else "--no-collation");
    gen_run.addArg(if (enable_idna) "--idna" else "--no-idna");

    const tables_module = b.createModule(.{
        .root_source_file = tables_file,
    });

    const unorm_module = b.addModule("unorm", .{
        .root_source_file = b.path("src/unorm.zig"),
        .target = target,
        .optimize = optimize,
    });
    unorm_module.addImport("tables", tables_module);
    unorm_module.addImport("build_options", options.createModule());

    // Benchmarks always measure optimized code, independent of
    // the -Doptimize setting used for tests and examples.
    const bench_step = b.step("bench", "Run throughput benchmarks (ReleaseFast)");
    const bench_module = b.createModule(.{
        .root_source_file = b.path("src/unorm.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    });
    bench_module.addImport("tables", tables_module);
    bench_module.addImport("build_options", options.createModule());
    const bench = b.addExecutable(.{
        .name = "unorm-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/bench.zig"),
            .target = target,
            .optimize = .ReleaseFast,
        }),
    });
    bench.root_module.addImport("unorm", bench_module);
    const run_bench = b.addRunArtifact(bench);
    bench_step.dependOn(&run_bench.step);

    const test_step = b.step("test", "Run all tests including Unicode conformance suites");
    const tests = b.addTest(.{
        .name = "unorm-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/all.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    tests.root_module.addImport("unorm", unorm_module);
    tests.root_module.addAnonymousImport("NormalizationTest.txt", .{
        .root_source_file = b.path("data/conformance/NormalizationTest.txt"),
    });
    tests.root_module.addAnonymousImport("WordBreakTest.txt", .{
        .root_source_file = b.path("data/conformance/WordBreakTest.txt"),
    });
    tests.root_module.addAnonymousImport("SentenceBreakTest.txt", .{
        .root_source_file = b.path("data/conformance/SentenceBreakTest.txt"),
    });
    tests.root_module.addAnonymousImport("LineBreakTest.txt", .{
        .root_source_file = b.path("data/conformance/LineBreakTest.txt"),
    });
    tests.root_module.addAnonymousImport("differential.txt", .{
        .root_source_file = b.path("tests/data/differential.txt"),
    });
    tests.root_module.addAnonymousImport("CollationTest_NON_IGNORABLE.txt", .{
        .root_source_file = b.path("data/conformance/CollationTest_NON_IGNORABLE.txt"),
    });
    tests.root_module.addAnonymousImport("CollationTest_SHIFTED.txt", .{
        .root_source_file = b.path("data/conformance/CollationTest_SHIFTED.txt"),
    });
    tests.root_module.addAnonymousImport("IdnaTestV2.txt", .{
        .root_source_file = b.path("data/conformance/IdnaTestV2.txt"),
    });
    const run_tests = b.addRunArtifact(tests);
    test_step.dependOn(&run_tests.step);

    // Unit tests inside src/ run as a test artifact rooted at
    // the library module; test blocks in a dependency module
    // are not collected by the tests/all.zig artifact.
    const unit_tests = b.addTest(.{
        .name = "unorm-unit-tests",
        .root_module = unorm_module,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    test_step.dependOn(&run_unit_tests.step);

    // Generator unit tests: the table generator's data-driven
    // derivations (implicit-weight classes) are tested
    // directly so a future Unicode bump cannot silently
    // break them.
    const gen_tests = b.addTest(.{
        .name = "gen-tables-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/gen_tables.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_gen_tests = b.addRunArtifact(gen_tests);
    test_step.dependOn(&run_gen_tests.step);

    const examples_step = b.step("examples", "Build and run all examples");
    const example_names = [_][]const u8{
        "filename_canonical",
        "search_key",
        "word_count",
        "line_wrap",
        "case_mapping",
        "collation_sort",
        "idna_convert",
    };
    for (example_names) |name| {
        const exe = b.addExecutable(.{
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("examples/{s}.zig", .{name})),
                .target = target,
                .optimize = optimize,
            }),
        });
        exe.root_module.addImport("unorm", unorm_module);
        const run = b.addRunArtifact(exe);
        examples_step.dependOn(&run.step);
    }
}

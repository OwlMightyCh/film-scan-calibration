#pragma once

#include <cstddef>
#include <functional>
#include <limits>
#include <string>
#include <utility>
#include <vector>

#include "scancore/fit.hpp"
#include "scancore/spectra.hpp"

namespace scancore {

// Staged C-41 ColorChecker calibration on top of fit.hpp: fit_stages
// (colorchecker_calibration.py:274), leave-one-out folds (loo_all:304), the
// stage table and recommendation (recommend:475), the light-scenario bracket
// (analysis_main:1230-1308) and the alternatives pass (alternatives_pass:659).
// Every function takes a const RouteSetup so folds and cases can share it
// across threads, each thread with its own FitWorkspace.

// colorchecker_calibration.py:90-99.
inline constexpr int kGreysFirst = 18;              // GREYS = range(18, 24)
inline constexpr double kLooMargin = 0.25;          // LOO_MARGIN
inline constexpr double kLooGapRatio = 1.5;         // LOO_GAP_RATIO
inline constexpr double kBracketSpreadMax = 0.02;   // BRACKET_SPREAD_MAX
inline constexpr int kMinUsable = 6;                // MIN_USABLE

namespace detail {
// route_c41.py:189 Setup.bracket_limit.
double bracket_limit(const CalibRoute& setup, const std::string& name);
// Python round(x, 9) (round-half-even on the exact binary value).
double py_round9(double x);
// np.argmax: the first maximum; a NaN outranks every number (first NaN wins).
std::size_t np_argmax(const double* v, std::size_t n);
}  // namespace detail

// colorchecker_calibration.py:100-102 NAMES.
const std::string& patch_name(std::size_t patch);

// One stage's solved values over RouteSetup::params() (the value of a
// fit_stages dict entry).
struct StageValues {
    std::string name;
    // Rounded slider values (fit_one values); defaults outside the stage.
    std::vector<double> values;
    // Same with the stage's own parameters unrounded (fit_one unrounded).
    std::vector<double> unrounded;
};
using StageValuesList = std::vector<StageValues>;

// The entry called name, or nullptr.
const std::vector<double>* find_stage_values(const StageValuesList& list, const std::string& name);

// colorchecker_calibration.py:267 fit_set: usable patch indices in ascending
// order, restricted to stage.patches (default greys 19..24) when stage.fit ==
// "greys".
std::vector<std::size_t> fit_set(const RouteStage& stage, const std::vector<char>& usable);

// colorchecker_calibration.py:1236-1240: the usable patch list of the greys
// stage as Python renders it ("none" or "[19, 20, ...]").
std::string greys_usable_text(const RouteStage& stage, const std::vector<char>& usable);

// colorchecker_calibration.py:300 needs_fold: S0, fit "none" and greys-only
// stages on a colour patch do not fold.
bool needs_fold(const RouteStage& stage, std::size_t patch);

// check_cancel may run concurrently on batch workers. Throw to stop work;
// the first exception is rethrown on the caller after joining all workers.
// colorchecker_calibration.py:274 fit_stages. K and tlab are rows x 3
// row-major. Returns S0 (defaults) then the other stages in order. warm (may
// be null or empty) holds the warm solutions of the same stage names; each
// stage starts from the defaults, the earlier stages of this call in order,
// then warm's solution of the same stage. stages (may be null) replaces
// setup.stages() for the non-S0 loop; on_stage receives setup.stages()[0]
// first, then each stage with its solved values. A stage whose fit set is
// empty keeps the defaults and calls no solver. target_k (may be null) is
// the greys method's target k after node 3 for a density-objective stage.
StageValuesList fit_stages(const CalibRoute& setup, const double* K, const double* tlab,
                           std::size_t rows, const std::vector<char>& usable,
                           const StageValuesList* warm,
                           const std::vector<const RouteStage*>* stages,
                           const std::function<void(const RouteStage&, const std::vector<double>&)>& on_stage,
                           FitWorkspace& workspace,
                           const std::function<void()>& check_cancel = {},
                           const double* target_k = nullptr);

// colorchecker_calibration.py:293 fold_fit: fit_stages with patch withheld;
// no warm start.
StageValuesList fold_fit(const CalibRoute& setup, const double* K, const double* tlab,
                         std::size_t rows, const std::vector<char>& usable, std::size_t patch,
                         const std::vector<const RouteStage*>* stages,
                         FitWorkspace& workspace,
                         const std::function<void()>& check_cancel = {},
                         const double* target_k = nullptr);

// colorchecker_calibration.py:304 loo_all result: per stage (stages order) and
// row, the held-out dE2000; NaN for N5, unusable patches and rows excluded by
// `patches`.
struct LooResult {
    std::vector<std::string> names;
    std::vector<std::vector<double>> loo;
};
const std::vector<double>* find_loo(const LooResult& result, const std::string& name);

// colorchecker_calibration.py:304 loo_all. full is fit_stages on the full
// usable set. patches, when not null, is a mask over the rows (nonzero = the
// patch may be held out). Folds run on `threads` threads (at least one), each
// with its own FitWorkspace; results are stored by fold index, so the output
// never depends on completion order. on_fold(patch, k, n) fires after the
// folds finish, in fold-index order (the order of a jobs=1 Runner).
LooResult loo_all(const CalibRoute& setup, const double* K, const double* tlab,
                  std::size_t rows, const std::vector<char>& usable,
                  const StageValuesList& full,
                  const std::vector<const RouteStage*>* stages,
                  const std::vector<char>* patches, std::size_t threads,
                  const std::function<void(std::size_t patch, std::size_t k, std::size_t n)>& on_fold,
                  const std::function<void()>& check_cancel = {},
                  const double* target_k = nullptr);

// colorchecker_calibration.py:327 run_folds over an existing RouteSetup:
// loo_all with `patches` and `threads`.
LooResult run_folds(const CalibRoute& setup, const double* K, const double* tlab,
                    std::size_t rows, const std::vector<char>& usable,
                    const StageValuesList& full, const std::vector<char>* patches,
                    std::size_t threads,
                    const std::vector<const RouteStage*>* stages = nullptr,
                    const double* target_k = nullptr);

// colorchecker_calibration.py:430 block. max_patch is 1-based; -1 is Python
// None (no usable patch).
struct BlockStats {
    double mean = std::numeric_limits<double>::quiet_NaN();
    double colours = std::numeric_limits<double>::quiet_NaN();
    double greys = std::numeric_limits<double>::quiet_NaN();
    double max = std::numeric_limits<double>::quiet_NaN();
    int max_patch = -1;
};
BlockStats block(const double* de, std::size_t n, const std::vector<char>& usable);

// colorchecker_calibration.py:421 common_eval_set. targets holds rows x 3
// arrays or nullptr (Python None).
std::vector<char> common_eval_set(const std::vector<char>& usable,
                                  const std::vector<const double*>& targets);

// colorchecker_calibration.py:441, :449, :455.
std::pair<std::size_t, std::size_t> stage_dof(const RouteStage& stage, const std::vector<char>& usable);
bool stage_eligible(const RouteStage& stage, const std::vector<char>& usable);
std::vector<std::string> at_limit_ids(const CalibRoute& setup, const RouteStage& stage,
                                      const std::vector<double>& values);

// One row of analysis_main:1238-1250 without the route's stage_extras and
// basis_label. values and the stage's at_limit names are in RouteSetup::params()
// and params order.
struct StageRow {
    std::string name;
    std::size_t n_params = 0;
    std::string basis;
    bool eligible = true;
    std::vector<std::string> at_limit;
    std::vector<double> values;
    std::vector<double> de;
    std::vector<double> loo;
    BlockStats in_block;
    BlockStats loo_block;
};

// colorchecker_calibration.py:475 recommend: winning row index. Only eligible
// rows compete; within kLooMargin of the best held-out mean the fewer
// parameters win, ties to the lower held-out mean, equal keys to the first row.
std::size_t recommend(const std::vector<StageRow>& rows);

// analysis_main flag row: flag, where, detail.
struct FlagRow {
    std::string flag;
    std::string where;
    std::string detail;
};

// One colorchecker_calibration.py:673-702 alternatives_pass row. values,
// baseline and shift are aligned with rec_stage.params and set when has_fit;
// target_max_de2000 and target_patch (1-based) are set when has_target; error
// is set when has_error.
struct AlternativeRow {
    std::string group;
    std::string name;
    bool has_error = false;
    std::string error;
    bool has_target = false;
    double target_max_de2000 = 0.0;
    int target_patch = 0;
    bool has_fit = false;
    std::size_t n_patches = 0;
    std::vector<double> values;
    std::vector<double> baseline;
    std::vector<double> shift;
};

struct AlternativesResult {
    std::vector<AlternativeRow> rows;
    std::vector<FlagRow> flag_rows;
};

// colorchecker_calibration.py:659 alternatives_pass for the C-41 route: the
// alternative targets come from chart_alternatives(model, model.pack(),
// light_case, T0[kN5Patch, 1] * setup.dmax()) and RouteSetup::target_lab
// (route_c41.py:270-318). T0 is the central target k (24 x 3); Kfill, tlab0
// and usable are the central inputs; rec is the recommended stage row and
// rec_stage its RouteStage. Fits start from rec.values; the baseline cache is
// keyed by the fitted patch index tuple.
AlternativesResult alternatives_pass(const CalibRoute& setup, const ChartModel& model,
                                     const LightCase& light_case, const double* T0,
                                     const double* Kfill, const double* tlab0,
                                     const std::vector<char>& usable,
                                     const StageRow& rec, const RouteStage& rec_stage,
                                     FitWorkspace& workspace,
                                     const std::function<void()>& check_cancel = {});

// One light case of light_set with the target of colorchecker_calibration.py:646
// build_targets (has_target false carries build_targets' error text).
struct ScenarioTarget {
    LightCase light_case;
    bool has_target = false;
    std::vector<double> T;  // 24 x 3 target k, NaN outside support
    double s = 0.0;
    std::string error;
};

// Receives the arguments of CC's progress(k, n, text, step) calls: step true
// is the '[k/n] text' step line, step false the '  (k/n) text' counter line.
using ProgressCallback = std::function<void(int k, int n, const std::string& text, bool step)>;
// Receives one say() line printed by analysis_main in order.
using SayCallback = std::function<void(const std::string& line)>;

// One alternative target of a route: its target Lab (24 x 3, NaN where none)
// or the route's error text.
struct AlternativeLab {
    std::string group;
    std::string name;
    bool has_target = false;
    std::vector<double> tlab;
    // greys method: target k after node 3, unclamped (24 x 3, NaN rows stay).
    std::vector<double> tk;
    std::string error;
};
using AlternativesProvider =
    std::function<std::vector<AlternativeLab>(const LightCase& light_case, const double* T0)>;

// One analysis_main:1274-1288 case_notes entry: error text, or exposure and
// usable patch count.
struct CaseNote {
    std::string label;
    bool has_error = false;
    std::string error;
    double exposure = 0.0;
    int usable = 0;
};

// analysis_main:1294-1297 bracket entry for one RouteSetup::params() control.
struct BracketValue {
    double central = 0.0;
    double min = 0.0;
    double max = 0.0;
    double spread = 0.0;
};

// analysis_main:1284-1286 per-stage in-sample means over the common patch set,
// one per solved case (case order), and their range when common_ok.
struct StageScenarioMeans {
    std::string stage;
    std::vector<double> in_means;
    bool has_range = false;
    double min = 0.0;
    double max = 0.0;
};

struct Bracket {
    std::vector<BracketValue> sliders;  // RouteSetup::params() order
    std::vector<StageScenarioMeans> in_means;  // setup.stages() from index 1
    bool common_ok = false;
    std::vector<int> common_set;  // 1-based patch numbers
};

// The staged pass of analysis_main steps 4-11 without the route's own
// stage_extras, basis_label, target_outside and recommended_flags.
struct CalibrationStagesResult {
    StageValuesList sols;                 // fit_stages on the central target
    LooResult loos;                       // loo_all
    std::vector<StageRow> stages;         // setup.stages() order
    std::size_t recommended = 0;          // index into stages
    Bracket bracket;
    std::vector<CaseNote> cases;          // case_notes
    std::vector<std::string> incomplete;
    std::vector<AlternativeRow> alternatives;
    std::vector<FlagRow> flags;
    // One entry per scenario: the central sols filled for the central case,
    // the warm fit_stages result for each other solved case, empty when the
    // scenario has no target.
    std::vector<StageValuesList> scenario_solutions;
    std::vector<char> scenario_solved;
};

// Hook called inside calibration_pass after the alternatives' flag rows and
// before NO_SUPPORTED_IMPROVEMENT and LOO_GAP, for the route's own flag rows
// (analysis_main:1309 recommended_flags). It appends to the list in place.
using RecommendedFlagsHook =
    std::function<void(const StageRow& rec, const RouteStage& rec_stage,
                       std::vector<FlagRow>& flags)>;

// Route-neutral alternatives pass, as alternatives_pass but with the route's
// alternative target list supplied by provider.
AlternativesResult alternatives_pass_core(const CalibRoute& setup, const AlternativesProvider& provider,
                                          const LightCase& light_case, const double* T0,
                                          const double* Kfill, const double* tlab0,
                                          const std::vector<char>& usable, const StageRow& rec,
                                          const RouteStage& rec_stage, FitWorkspace& workspace,
                                          const std::function<void()>& check_cancel = {});

// analysis_main steps 4-11 for the C-41 route: fit_stages, loo_all, the stage
// table, recommend, alternatives_pass, the light-scenario refits with warm
// starts, the bracket and the flags (UNDERDETERMINED, SCENARIO_INCOMPLETE,
// AT_LIMIT, BRACKET_SPREAD, NO_SUPPORTED_IMPROVEMENT, LOO_GAP). K (raw, NaN
// allowed) and Kfill are 24 x 3; tlab0 is the central target Lab; scenarios
// follow model.pack().cases with the central case at pack.central_index (the
// fits use Kfill, the finite-row mask of `de` uses K). threads sizes the fold
// and scenario pools. on_progress receives CC's progress() calls for these
// steps in order: (4, 7, "Fitting the stages"), (5, 7, "Leave-one-out
// refits"), the fold counters, (6, 7, "Light scenarios (N refits besides the
// central case)"), the scenario counters. on_recommended runs between the
// alternatives' flags and NO_SUPPORTED_IMPROVEMENT.
// before, when set, is the route S0 is scored through
// (colorchecker_calibration.stage_route): node 2 at the target's Gamma.
CalibrationStagesResult calibration_pass(const CalibRoute& setup, const ChartModel& model,
                                         const double* K, const double* Kfill,
                                         const std::vector<char>& usable, const double* tlab0,
                                         const std::vector<ScenarioTarget>& scenarios,
                                         std::size_t threads,
                                         const ProgressCallback& on_progress = ProgressCallback(),
                                         const RecommendedFlagsHook& on_recommended =
                                             RecommendedFlagsHook(),
                                         const std::function<void()>& check_cancel = {},
                                         const CalibRoute* before = nullptr);

// Route-neutral calibration_pass: setup is either route; the alternatives
// come from provider; the say callback (when set) receives the stage lines
// "  <stage> <stage_desc>: mean dE <x>" in order.
CalibrationStagesResult calibration_pass_core(const CalibRoute& setup, const LightCase& central_case,
                                              std::size_t central_index,
                                              const AlternativesProvider& provider,
                                              const double* K, const double* Kfill,
                                              const std::vector<char>& usable, const double* tlab0,
                                              const std::vector<ScenarioTarget>& scenarios,
                                              std::size_t threads,
                                              const ProgressCallback& on_progress = {},
                                              const RecommendedFlagsHook& on_recommended = {},
                                              const SayCallback& on_say = {},
                                              const std::function<void()>& check_cancel = {},
                                              const CalibRoute* before = nullptr);

}  // namespace scancore

#!/usr/bin/env python3
"""Compile the CEF text-input observer and replay its IME focus events.

Preexisting files in 0004 are seeded from the patch's old hunk contexts.
The observer sources are created by the patches in a disposable tree.
"""
from pathlib import Path
import re
import subprocess
import tempfile

PATCHES = Path(__file__).resolve().parent
BASE = PATCHES / '0004-native-text-state.patch'
FOLLOW_UP = PATCHES / '0138-external-text-input-dynamic-editable.patch'
SOURCE = Path('cef/libcef/browser/views/external_text_input.cc')
HEADERS = (
    'base/functional/callback.h',
    'base/memory/raw_ptr.h',
    'content/browser/renderer_host/render_widget_host_impl.h',
    'content/browser/renderer_host/text_input_manager.h',
    'content/browser/web_contents/web_contents_impl.h',
    'content/public/browser/focused_node_details.h',
    'content/public/browser/global_dom_node_id.h',
    'content/public/browser/render_frame_host.h',
    'content/public/browser/weak_document_ptr.h',
    'content/public/browser/web_contents_observer.h',
    'ui/base/ime/text_input_flags.h',
    'ui/base/ime/text_input_type.h',
    'ui/gfx/geometry/rect.h',
    'ui/gfx/range/range.h',
)

# Keep the Chromium API surface small so the production observer owns all
# focus transitions. Geometry and surrounding text are outside these cases.
MOCKS = r"""
#pragma once
#include <functional>
#include <optional>
#include <string>
#include <utility>
#include <vector>

template <typename T>
using raw_ptr = T*;
namespace base {
template <typename Signature>
class RepeatingCallback;
template <typename Arg>
class RepeatingCallback<void(Arg)> {
 public:
  explicit RepeatingCallback(std::function<void(Arg)> callback)
      : callback_(std::move(callback)) {}
  explicit operator bool() const { return bool(callback_); }
  void Run(Arg arg) const { callback_(std::move(arg)); }

 private:
  std::function<void(Arg)> callback_;
};
}
namespace ui {
enum TextInputType { TEXT_INPUT_TYPE_NONE, TEXT_INPUT_TYPE_TEXT,
                     TEXT_INPUT_TYPE_PASSWORD, TEXT_INPUT_TYPE_CONTENT_EDITABLE };
constexpr unsigned TEXT_INPUT_FLAG_HAS_BEEN_PASSWORD = 1u;
constexpr unsigned TEXT_INPUT_FLAG_HAS_BEEN_CUSTOM_PASSWORD = 2u;
}
namespace gfx {
struct Rect {};
struct Range {
  int start = 0;
  int end = 0;
  static Range InvalidRange() { return {-1, -1}; }
  bool IsValid() const { return start >= 0; }
  bool is_empty() const { return start == end; }
  size_t length() const { return end - start; }
  bool operator==(const Range&) const = default;
};
}
namespace content {
struct RenderWidgetHostViewBase {};
struct RenderWidgetHost {
  RenderWidgetHostViewBase* view;
  RenderWidgetHostViewBase* GetView() const { return view; }
};
struct RenderFrameHost;
// A frame can outlive its document, so a weak pointer captures its generation.
struct WeakDocumentPtr {
  RenderFrameHost* frame = nullptr;
  unsigned generation = 0;
  RenderFrameHost* AsRenderFrameHostIfValid() const;
};
struct RenderFrameHost {
  RenderWidgetHost* widget;
  bool active = true;
  unsigned document_generation = 0;
  bool IsActive() const { return active; }
  RenderWidgetHost* GetRenderWidgetHost() const { return widget; }
  WeakDocumentPtr GetWeakDocumentPtr() { return {this, document_generation}; }
};
inline RenderFrameHost* WeakDocumentPtr::AsRenderFrameHostIfValid() const {
  return frame && frame->document_generation == generation ? frame : nullptr;
}
struct GlobalDOMNodeId {
  WeakDocumentPtr document;
  struct DomId {
    int id = 0;
    bool is_null() const { return id == 0; }
    int value() const { return id; }
  } target_element_dom_id;
};
struct FocusedNodeDetails { GlobalDOMNodeId global_dom_node_id; };
struct Page {};
struct WebContents {
  RenderFrameHost* frame = nullptr;
  RenderFrameHost* GetFocusedFrame() const { return frame; }
};
class WebContentsObserver {
 public:
  explicit WebContentsObserver(WebContents* contents) : contents_(contents) {}
  virtual ~WebContentsObserver() = default;
  WebContents* web_contents() const { return contents_; }
  virtual void WebContentsDestroyed() {}
  virtual void OnWebContentsFocused(RenderWidgetHost*) {}
  virtual void OnWebContentsLostFocus(RenderWidgetHost*) {}
  virtual void OnFocusChangedInPage(const FocusedNodeDetails&) {}
  virtual void OnFrameFocused(RenderFrameHost*) {}
  virtual void PrimaryPageChanged(Page&) {}
  virtual void RenderFrameDeleted(RenderFrameHost*) {}
  virtual void OnTextSelectionChanged() {}

 private:
  WebContents* contents_;
};
struct TextInputState {
  ui::TextInputType type;
  int node_id;
  unsigned flags = 0;
  gfx::Range selection;
  std::optional<gfx::Range> composition = std::nullopt;
};
struct TextSelection {
  std::u16string text() const { return {}; }
  size_t offset() const { return 0; }
  gfx::Range range() const { return {}; }
};
struct SelectionRegion {
  gfx::Rect first_selection_rect;
  gfx::Rect caret_rect;
};
struct CompositionRangeInfo {
  gfx::Range range;
  std::vector<gfx::Rect> character_bounds;
};
struct TextInputManager {
  struct Observer {
    virtual ~Observer() = default;
    virtual void OnUpdateTextInputStateCalled(
        TextInputManager*, RenderWidgetHostViewBase*, bool) = 0;
    virtual void OnImeCancelComposition(
        TextInputManager*, RenderWidgetHostViewBase*) = 0;
    virtual void OnSelectionBoundsChanged(
        TextInputManager*, RenderWidgetHostViewBase*) = 0;
    virtual void OnImeCompositionRangeChanged(
        TextInputManager*, RenderWidgetHostViewBase*, bool) = 0;
    virtual void OnTextSelectionChanged(
        TextInputManager*, RenderWidgetHostViewBase*) = 0;
  };
  Observer* observer = nullptr;
  RenderWidgetHost* widget = nullptr;
  std::optional<TextInputState> state;
  void AddObserver(Observer* value) { observer = value; }
  void RemoveObserver(Observer*) { observer = nullptr; }
  RenderWidgetHost* GetActiveWidget() const { return widget; }
  const TextInputState* GetTextInputState() const {
    return state ? &*state : nullptr;
  }
  const TextSelection* GetTextSelection() const { return nullptr; }
  std::optional<gfx::Rect> GetTextSelectionBounds() const { return std::nullopt; }
  const SelectionRegion* GetSelectionRegion() const { return nullptr; }
  const CompositionRangeInfo* GetCompositionRangeInfo() const { return nullptr; }
};
struct WebContentsImpl : WebContents {
  TextInputManager manager;
  TextInputManager* GetTextInputManager() { return &manager; }
};
}
"""

DRIVER = r"""
#include "external_text_input.h"
#include <iostream>
#include <stdexcept>
#include <string_view>

void Check(bool condition, const char* message) {
  if (!condition)
    throw std::runtime_error(message);
}

struct Fixture {
  content::RenderWidgetHostViewBase view, other_view;
  content::RenderWidgetHost widget{&view}, other_widget{&other_view};
  content::RenderFrameHost frame{&widget}, other_frame{&other_widget};
  content::WebContentsImpl contents;
  std::vector<CefExternalTextSnapshot> events;
  CefExternalTextInput input{
      &contents, CefExternalTextInput::Callback(
                     [this](auto snapshot) { events.push_back(snapshot); })};

  Fixture() {
    contents.frame = &frame;
    contents.manager.widget = &widget;
    input.OnWebContentsFocused(&widget);
  }

  void Focus(int id) {
    input.OnFocusChangedInPage({{frame.GetWeakDocumentPtr(), {id}}});
  }

  void SetState(int id, ui::TextInputType type = ui::TEXT_INPUT_TYPE_TEXT) {
    contents.manager.state = {type, id, 0, {}};
  }

  void Update() {
    contents.manager.observer->OnUpdateTextInputStateCalled(
        &contents.manager, &view, true);
  }

  const CefExternalTextSnapshot& Last() const { return events.back(); }

  bool Live(int id) const {
    return Last().editable && Last().node == id && !Last().cancelled &&
           input.MatchesFocus(Last().focus_token);
  }
};

void DynamicEditable() {
  Fixture fixture;
  fixture.SetState(0, ui::TEXT_INPUT_TYPE_NONE);
  fixture.Focus(0);
  fixture.Update();
  Check(!fixture.Last().focus_token, "noneditable focus gained an IME token");

  // A style or attribute change can make the same focused element editable.
  fixture.SetState(7, ui::TEXT_INPUT_TYPE_CONTENT_EDITABLE);
  fixture.Update();
  Check(fixture.Live(7), "dynamic editable never gained a live native target");
  const auto initial_token = fixture.Last().focus_token;
  fixture.Update();
  Check(fixture.Live(7) && fixture.Last().focus_token == initial_token,
        "same-node update replaced the token");
  fixture.input.OnWebContentsLostFocus(&fixture.widget);
  Check(fixture.Last().cancelled && !fixture.Last().focus_token &&
            !fixture.input.MatchesFocus(initial_token),
        "blur left native input authorized");
  fixture.input.OnWebContentsFocused(&fixture.widget);
  Check(fixture.Live(7) && fixture.Last().focus_token != initial_token,
        "refocus lost the adopted editor or reused the token");
}

void StaleUpdate() {
  Fixture fixture;
  fixture.SetState(41);
  fixture.Focus(41);
  fixture.Update();
  Check(fixture.Live(41), "Field A never had exact DOM focus");

  // The frame and widget are still current when the late Field A update arrives.
  fixture.Focus(0);
  fixture.Update();
  Check(!fixture.Last().focus_token, "body focus accepted the departing node");
  fixture.SetState(0, ui::TEXT_INPUT_TYPE_NONE);
  fixture.Update();
  fixture.SetState(41);
  fixture.Update();
  Check(fixture.Live(41), "clearing editable state did not release the stale ID");

  fixture.Focus(0);
  fixture.Update();
  Check(!fixture.Last().focus_token, "body focus accepted an adopted departing node");
}

void StateBeforeFocus() {
  Fixture fixture;
  // Renderer state can precede the explicit DOM focus notification.
  fixture.SetState(17);
  fixture.Update();
  fixture.events.clear();
  fixture.Focus(17);
  Check(fixture.events.size() == 2 && fixture.events[0].cancelled &&
            fixture.Live(17),
        "matching focus must cancel then publish the existing renderer state");

  fixture.SetState(18);
  fixture.Update();
  Check(!fixture.Last().focus_token, "renderer state bypassed an explicit DOM ID");
}

void ImeCancellation() {
  Fixture fixture;
  fixture.SetState(25);
  fixture.Focus(25);
  fixture.Update();
  const auto old_token = fixture.Last().focus_token;
  fixture.events.clear();
  fixture.input.OnImeCancelComposition(&fixture.contents.manager, &fixture.other_view);
  Check(fixture.events.empty(), "inactive view cancelled the active editor");
  fixture.input.OnImeCancelComposition(&fixture.contents.manager, &fixture.view);
  Check(fixture.events.size() == 2 && fixture.events[0].cancelled &&
            fixture.Live(25),
        "IME cancellation must cancel then republish the editor");
  const auto new_token = fixture.Last().focus_token;
  Check(new_token != old_token && fixture.events[0].focus_token == new_token &&
            !fixture.input.MatchesFocus(old_token),
        "IME cancellation did not retire the old token");
}

void AdoptedFrameCallbacks() {
  Fixture fixture;
  fixture.Focus(0);
  fixture.SetState(31);
  const gfx::Range composition{2, 5};
  fixture.contents.manager.state->composition = composition;
  fixture.Update();
  Check(fixture.Live(31), "renderer-only focus was not adopted");
  const auto token = fixture.Last().focus_token;
  fixture.events.clear();

  // An unrelated iframe can disappear while the adopted editor is composing.
  fixture.input.RenderFrameDeleted(&fixture.other_frame);
  Check(fixture.events.empty() && fixture.input.MatchesFocus(token),
        "unrelated frame deletion interrupted the adopted editor");
  fixture.input.Publish();
  Check(fixture.Live(31) && fixture.Last().focus_token == token &&
            fixture.Last().composition == composition,
        "unrelated frame deletion lost the published editor or composition");
  fixture.events.clear();

  // Duplicate focus callbacks leave the editor in the same document.
  fixture.input.OnFrameFocused(&fixture.frame);
  Check(fixture.events.empty() && fixture.input.MatchesFocus(token),
        "duplicate frame focus interrupted the adopted editor");

  // Keep the widget and state active to exercise the owning frame check.
  fixture.input.RenderFrameDeleted(&fixture.frame);
  Check(fixture.events.size() == 1 && fixture.Last().cancelled &&
            !fixture.Last().focus_token && !fixture.input.MatchesFocus(token),
        "owning frame deletion must cancel and clear the adopted target");
}

void FrameAndPageResets() {
  Fixture fixture;
  fixture.Focus(0);
  fixture.SetState(31);
  fixture.Update();
  Check(fixture.Live(31), "renderer-only focus was not adopted");

  // A different focused frame retires the editor before its state changes.
  fixture.contents.frame = &fixture.other_frame;
  fixture.input.OnFrameFocused(&fixture.other_frame);
  Check(fixture.Last().cancelled && !fixture.Last().focus_token,
        "frame change kept the adopted node");
  fixture.contents.frame = &fixture.frame;
  fixture.SetState(32);
  fixture.Update();
  Check(fixture.Live(32), "failed to adopt an editor after the frame reset");
  content::Page page;
  fixture.input.PrimaryPageChanged(page);
  Check(fixture.Last().cancelled && !fixture.Last().focus_token,
        "page change kept the adopted node");
}

void DocumentReplacement() {
  Fixture fixture;
  fixture.Focus(0);
  fixture.SetState(33);
  fixture.Update();
  Check(fixture.Live(33), "renderer-only focus was not adopted");
  const auto old_token = fixture.Last().focus_token;

  // A replacement document can reuse the frame, widget, and node ID.
  ++fixture.frame.document_generation;
  Check(!fixture.input.MatchesFocus(old_token),
        "replacement document accepted the old focus token");
  fixture.input.Publish();
  Check(!fixture.Last().editable && !fixture.Last().focus_token,
        "replacement document published the old editor");
  fixture.Update();
  Check(fixture.Live(33) && fixture.Last().focus_token != old_token,
        "replacement document must receive a fresh focus token");
}

void AdoptionGuards() {
  Fixture fixture;
  fixture.Focus(0);
  fixture.SetState(0);
  fixture.Update();
  Check(!fixture.Last().focus_token, "a zero node ID was adopted");
  fixture.SetState(51);
  fixture.frame.active = false;
  fixture.Update();
  Check(!fixture.Last().focus_token, "an inactive frame was adopted");
  fixture.frame.active = true;
  fixture.contents.manager.widget = &fixture.other_widget;
  fixture.Update();
  Check(!fixture.Last().focus_token, "a widget from another frame was adopted");
  fixture.contents.manager.widget = &fixture.widget;
  // Unrelated views must not adopt a new renderer-only target.
  fixture.contents.manager.observer->OnUpdateTextInputStateCalled(
      &fixture.contents.manager, &fixture.other_view, true);
  Check(!fixture.Last().focus_token, "an unrelated view adopted a new target");
  fixture.Update();
  Check(fixture.Live(51), "matching frame and view were rejected");
  const auto old_token = fixture.Last().focus_token;
  // Background subframe updates keep a valid adopted main-frame editor intact.
  fixture.contents.manager.observer->OnUpdateTextInputStateCalled(
      &fixture.contents.manager, &fixture.other_view, false);
  Check(fixture.Live(51) && fixture.Last().focus_token == old_token,
        "an unrelated view update retired a valid adopted target");
  // Losing the active frame match immediately retires the adopted target.
  fixture.contents.manager.widget = &fixture.other_widget;
  fixture.Update();
  Check(!fixture.Last().focus_token && !fixture.input.MatchesFocus(old_token),
        "a mismatched active widget kept an adopted target");
  fixture.contents.manager.widget = &fixture.widget;
  fixture.Update();
  Check(fixture.Live(51) && fixture.Last().focus_token != old_token,
        "adoption after widget mismatch reused the old token");
  const auto matching_view_token = fixture.Last().focus_token;
  fixture.SetState(52);
  fixture.Update();
  Check(fixture.Live(52) && !fixture.input.MatchesFocus(matching_view_token),
        "a new renderer node reused the previous token");

  // Publishing after state returns must wait for a matching view update.
  fixture.contents.manager.state.reset();
  fixture.Update();
  fixture.SetState(52);
  fixture.input.Publish();
  Check(!fixture.Last().focus_token, "missing state kept the adopted target");
  fixture.input.WebContentsDestroyed();
  Check(fixture.Last().cancelled && !fixture.Last().focus_token &&
            !fixture.contents.manager.observer,
        "destruction left the observer attached");
}

int main() {
  const std::pair<const char*, void (*)()> cases[] = {
      {"dynamic editable and blur/refocus", DynamicEditable},
      {"stale departing nodes", StaleUpdate},
      {"state before DOM focus", StateBeforeFocus},
      {"IME cancellation token", ImeCancellation},
      {"adopted frame callbacks", AdoptedFrameCallbacks},
      {"frame and page resets", FrameAndPageResets},
      {"adopted document replacement", DocumentReplacement},
      {"adoption guards and destruction", AdoptionGuards},
  };
  for (const auto& [name, run] : cases) {
    try {
      run();
      std::cout << "PASS " << name << '\n';
    } catch (const std::exception& error) {
      std::cerr << "FAIL " << name << ": " << error.what() << '\n';
      return 1;
    }
  }
}
"""


def write(path, contents):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(contents)


def seed_base(root):
    # Only the old hunks need preexisting files. Preserve their exact context
    # and line numbers so git apply can reject a malformed or offset patch.
    for section in re.split(r'(?m)(?=^diff --git )', BASE.read_text())[1:]:
        match = re.search(r'(?m)^--- a/(.+)$', section)
        if match is None:
            continue
        lines = []
        for hunk in re.split(r'(?m)(?=^@@ )', section)[1:]:
            header, *body = hunk.splitlines(keepends=True)
            start, count = map(int, re.match(r'@@ -(\d+),(\d+) ', header).groups())
            old = [line[1:] for line in body if line.startswith((' ', '-'))]
            if len(lines) >= start or len(old) != count:
                raise AssertionError(f'Bad preimage range for {match[1]}: {header}')
            lines.extend('// Fixture padding\n' for _ in range(len(lines), start - 1))
            lines.extend(old)
        write(root / match[1], ''.join(lines))


def files(root):
    return {p.relative_to(root): p.read_bytes()
            for p in root.rglob('*') if p.is_file()}


def apply(root, patch, reverse=False):
    command = ['git', 'apply', '--verbose', '--whitespace=error']
    if reverse:
        command.append('--reverse')
    result = subprocess.run([*command, str(patch)], cwd=root, text=True,
                            capture_output=True)
    clean_lines = r'Checking patch .+\.\.\.|Applied patch .+ cleanly\.'
    output = result.stderr.splitlines()
    if (result.returncode or result.stdout or not output or
            any(not re.fullmatch(clean_lines, line) for line in output)):
        raise AssertionError(f'{patch.name}: {result.stdout}{result.stderr}')
    operation = 'Reverse' if reverse else 'Apply'
    print(f"{operation} {patch.name}: {result.stderr.count(' cleanly.')} files cleanly",
          flush=True)


def compile_observer(root, source, name):
    executable = root / name
    subprocess.run([
        'clang++', '-std=c++20', '-Wall', '-Wextra', '-Werror',
        '-I', str(root / 'include'), '-I', str(source.parent),
        str(source), str(root / 'driver.cc'), '-o', str(executable),
    ], cwd=root, check=True)
    return executable


def main():
    with tempfile.TemporaryDirectory(dir='/tmp', prefix='yab-cef-text-input-') as folder:
        root = Path(folder)
        tree = root / 'source'
        seed_base(tree)
        original = files(tree)
        apply(tree, BASE)
        baseline = files(tree)

        write(root / 'include/mock_chromium.h', MOCKS)
        for header in HEADERS:
            write(root / 'include' / header, '#include "mock_chromium.h"\n')
        write(root / 'driver.cc', DRIVER)
        before = compile_observer(root, tree / SOURCE, 'before')
        expected = ('FAIL dynamic editable and blur/refocus: '
                    'dynamic editable never gained a live native target\n')
        result = subprocess.run([before], cwd=root,
                                text=True, capture_output=True)
        if result.returncode != 1 or result.stdout or result.stderr != expected:
            raise AssertionError(f'Unexpected baseline result: {result}')
        print(f'0004 baseline (expected): {result.stderr.strip()}', flush=True)

        apply(tree, FOLLOW_UP)
        patched = files(tree)
        edited = {path for path in patched if patched[path] != baseline.get(path)}
        if patched.keys() != baseline.keys() or edited != {SOURCE, SOURCE.with_suffix('.h')}:
            raise AssertionError(f'Unexpected files in {FOLLOW_UP.name}: {edited}')
        after = compile_observer(root, tree / SOURCE, 'after')
        subprocess.run([after], cwd=root, check=True)

        apply(tree, FOLLOW_UP, reverse=True)
        if files(tree) != baseline:
            raise AssertionError('Reversing 0138 did not restore the 0004 source')
        apply(tree, BASE, reverse=True)
        if files(tree) != original:
            raise AssertionError('Reversing 0004 did not restore the preimages')
        print('Exact file bytes restored after each reverse')


if __name__ == '__main__':
    main()

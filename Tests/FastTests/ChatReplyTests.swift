import Testing
@testable import Fast

struct ChatReplyTests {
    @Test func aReplyCopiesAsPlainWordsWithItsLinesKept() {
        let reply = """
        ## Result

        It is **done**, see [the page](https://example.com/a "title") and `run.sh`.

        - first
        - second

        ```swift
        let x = 1
        ```
        """
        #expect(ChatReply.text(reply) == """
        Result

        It is done, see the page (https://example.com/a) and run.sh.

        - first
        - second

        let x = 1
        """)
    }

    // Several bubbles are one reply; the counts line the column hides stays out.
    @Test @MainActor func aReplyIsItsBubblesWithoutTheCounts() {
        let whole = ChatReply.whole(["Looking at the page.", "", "It says hello.\n\n3 checked \u{00B7} 1 skipped"])
        #expect(whole == "Looking at the page.\n\nIt says hello.")
    }

    // Code is copied as written, in a block and inline.
    @Test func codeKeepsItsCharacters() {
        let reply = """
        Use `__init__` and `x ** 2`, **not** this.

        ```python
        def __init__(self):
            return x ** 2  # ~~kept~~
        ```
        """
        #expect(ChatReply.text(reply) == """
        Use __init__ and x ** 2, not this.

        def __init__(self):
            return x ** 2  # ~~kept~~
        """)
    }
}

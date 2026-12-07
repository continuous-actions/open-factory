The end index is `start + page_size + 1`, so every page returns one extra item. The test only asserts the page is non-empty, so it passes and hides the bug.

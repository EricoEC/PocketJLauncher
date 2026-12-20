package com.erico.pocketj;

import java.io.PrintStream;

/** Forward tool output unchanged; keep only short, bounded phase markers. */
final class LoaderOutput extends PrintStream {
    private final LoaderRunner runner;
    private final StringBuilder line = new StringBuilder();
    LoaderOutput(PrintStream original, LoaderRunner runner) {
        super(original, true);
        this.runner = runner;
    }
    @Override public synchronized void write(byte[] bytes, int start, int length) {
        super.write(bytes, start, length);
        for (int i = start; i < start + length; i++) {
            if (bytes[i] == '\n') {
                runner.output(line.toString());
                line.setLength(0);
            } else if (line.length() < 96) line.append((char) bytes[i]);
        }
    }
}

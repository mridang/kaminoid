package io.github.mridang.codegen;

/**
 * What {@link Cli} needs of the place it runs in: the files and the two output streams. A path is as the caller wrote
 * it, with {@code /} between its parts, and relative paths start at the working folder of the host.
 */
public interface Host {

    /**
     * Reads a text file. The document of a run may be a URL, which the host has fetched.
     *
     * @param path the file or URL
     * @return the text
     * @throws java.io.UncheckedIOException when it cannot be read
     */
    String readFile(String path);

    /**
     * Whether a file is there.
     *
     * @param path the file
     * @return true when it is
     */
    boolean exists(String path);

    /**
     * Writes a text file and the folders it needs.
     *
     * @param path the file
     * @param content the text, written as UTF-8
     * @throws java.io.UncheckedIOException when it cannot be written
     */
    void writeFile(String path, String content);

    /**
     * Prints a line to standard output.
     *
     * @param line the line, without its end
     */
    void stdout(String line);

    /**
     * Prints a line to standard error.
     *
     * @param line the line, without its end
     */
    void stderr(String line);
}

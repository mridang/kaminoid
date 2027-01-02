package io.github.mridang.codegen.spec;

import com.github.dockerjava.api.DockerClient;
import com.github.dockerjava.api.exception.NotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.List;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.testcontainers.DockerClientFactory;
import org.testcontainers.images.builder.ImageFromDockerfile;

/**
 * Resolves the image a spec runs in. Every language, and every variant of a language, has a
 * Dockerfile in {@code src/spec/resources/docker/<language>[-<variant>]/}, and the helper
 * containers have one each under {@code docker/helpers/}. The image is tagged with a hash of its
 * Dockerfile, so it is built only when it does not exist yet.
 *
 * <p>On CI the image is also kept as a tarball in {@code ~/.cache/openapi-gen-images/<name>/},
 * which the workflow caches with the Dockerfile as the key. A later run loads the tarball and
 * builds nothing. Elsewhere Docker's own image store is the cache.
 */
final class SpecImages {

  private static final Logger logger = LoggerFactory.getLogger(SpecImages.class);

  private static final String REPOSITORY = "kaminoid-spec";

  private static final Path TARBALLS =
      Path.of(System.getProperty("user.home"), ".cache", "openapi-gen-images");

  private static final boolean KEEP_TARBALLS = "true".equals(System.getenv("CI"));

  private static final ConcurrentHashMap<String, String> resolved = new ConcurrentHashMap<>();

  private SpecImages() {}

  /** The image of a spec's language and variant. */
  static String forSpec(LanguageSpec spec) {
    String language = spec.getGeneratorName().replace("-plus", "");
    return resolve(language + spec.getImageVariant());
  }

  /** The image of a helper container, such as {@code chasm}. */
  static String helper(String name) {
    return resolve("helpers/" + name);
  }

  private static String resolve(String key) {
    return resolved.computeIfAbsent(key, SpecImages::prepare);
  }

  private static String prepare(String key) {
    String resource = "docker/" + key + "/Dockerfile";
    String hash = hashOf(resource);
    String repository = REPOSITORY + "/" + key.replace('/', '-');
    String tag = repository + ":" + hash;
    DockerClient docker = DockerClientFactory.instance().client();
    if (exists(docker, tag)) {
      return tag;
    }
    Path tarball = TARBALLS.resolve(key).resolve(hash + ".tar");
    if (KEEP_TARBALLS && Files.isRegularFile(tarball) && load(docker, tarball, tag)) {
      return tag;
    }
    logger.info("Building {} from {}", tag, resource);
    new ImageFromDockerfile(tag, false).withFileFromClasspath("Dockerfile", resource).get();
    if (KEEP_TARBALLS) {
      save(repository, hash, tarball);
    }
    return tag;
  }

  private static String hashOf(String resource) {
    try (InputStream in = SpecImages.class.getClassLoader().getResourceAsStream(resource)) {
      if (in == null) {
        throw new IllegalStateException("No Dockerfile on the classpath at " + resource);
      }
      byte[] digest = MessageDigest.getInstance("SHA-256").digest(in.readAllBytes());
      return HexFormat.of().formatHex(digest).substring(0, 12);
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }

  private static boolean exists(DockerClient docker, String tag) {
    try {
      docker.inspectImageCmd(tag).exec();
      return true;
    } catch (NotFoundException e) {
      return false;
    }
  }

  /*
   * The tarballs are loaded and saved with the docker command, not through docker-java: its HTTP
   * client logs every byte of a request or response at DEBUG, and for an image of a gigabyte or
   * two that takes hours of CPU while the specs wait behind it.
   */
  private static boolean load(DockerClient docker, Path tarball, String tag) {
    logger.info("Loading {} from {}", tag, tarball);
    if (!docker("load", "--input", tarball.toString())) {
      logger.warn("Could not load {}; building it instead", tarball);
      return false;
    }
    boolean loaded = exists(docker, tag);
    if (loaded) {
      /* The image is in Docker's store now. The tarball would take the same space again
       * for the rest of the run, and a run that restored it exactly saves nothing. */
      try {
        Files.deleteIfExists(tarball);
      } catch (IOException e) {
        logger.warn("Could not delete {}", tarball, e);
      }
    }
    return loaded;
  }

  /** A failure to save is only a missed cache entry, so it never fails a test. */
  private static void save(String repository, String hash, Path tarball) {
    try {
      Files.createDirectories(tarball.getParent());
      try (Stream<Path> stale = Files.list(tarball.getParent())) {
        for (Path old : (Iterable<Path>) stale::iterator) {
          Files.deleteIfExists(old);
        }
      }
      Path partial = tarball.resolveSibling(tarball.getFileName() + ".part");
      if (docker("save", "--output", partial.toString(), repository + ":" + hash)) {
        Files.move(partial, tarball, StandardCopyOption.ATOMIC_MOVE);
      } else {
        Files.deleteIfExists(partial);
        logger.warn("Could not save {} to {}", repository, tarball);
      }
    } catch (IOException | RuntimeException e) {
      logger.warn("Could not save {} to {}", repository, tarball, e);
    }
  }

  /** Runs the docker command with the given arguments and says whether it succeeded. */
  private static boolean docker(String... arguments) {
    List<String> command = new ArrayList<>();
    command.add("docker");
    command.addAll(List.of(arguments));
    try {
      Process process =
          new ProcessBuilder(command)
              .redirectErrorStream(true)
              .redirectOutput(ProcessBuilder.Redirect.DISCARD)
              .start();
      if (!process.waitFor(30, TimeUnit.MINUTES)) {
        process.destroyForcibly();
        logger.warn("{} did not finish in 30 minutes", command);
        return false;
      }
      return process.exitValue() == 0;
    } catch (IOException e) {
      logger.warn("Could not run {}", command, e);
      return false;
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return false;
    }
  }
}

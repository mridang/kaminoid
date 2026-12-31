package io.github.mridang.codegen.spec.ruby;

import io.github.mridang.codegen.spec.DockerImageSpec;
import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;
import org.testcontainers.utility.DockerImageName;

@Tag("ruby")
interface RubySpec extends LanguageSpec, DockerImageSpec {

  @Override
  default String getGeneratorName() {
    return "ruby-plus";
  }

  @Override
  default DockerImageName getRuntimeImage() {
    return DockerImageName.parse("ruby:4.0-alpine");
  }

  @Override
  default String getDockerImage() {
    return "ruby:4.0-alpine";
  }

  @Override
  default Map<String, Object> getCodegenProperties() {
    return Map.of(
        "gemName", "petstore_client",
        "moduleName", "Petstore::Client",
        "clientClassName", "Petstore");
  }

  @Override
  default List<String> getSetupCommands() {
    /* The compiler toolchain without build-base: build-base also pulls in
     * fortify-headers, whose realpath wrapper aborts the zstd-ruby build on
     * musl ("PATH_MAX unset"). gcc, g++, make, musl-dev and linux-headers
     * build every native gem, the dev toolchain's (rbs/prism/strscan via
     * steep) and the :optional codec group's (brotli, zstd-ruby), so the
     * br/zstd decode tests run instead of skipping. */
    return List.of(
        "apk add --update-cache gcc g++ make musl-dev linux-headers > /dev/null 2>&1",
        "bundle install --quiet");
  }

  @Override
  default Map<String, String> getCacheEnv() {
    /* GEM_HOME moves the install location of new gems (and their compiled
     * native extensions) into the cached folder. GEM_PATH stays unset on
     * purpose: RubyGems then still searches its default directories, where
     * the image keeps the gems it bundles, so bigdecimal resolves to that
     * copy rather than recompiling from source. No custom BUNDLE_PATH,
     * which would isolate the project from those directories. No
     * BUNDLE_WITHOUT: the :optional codec group is installed as well. */
    return Map.of(
        "GEM_HOME", "/root/.cache/ruby/gems",
        "RUBOCOP_CACHE_ROOT", "/root/.cache/ruby/rubocop");
  }
}

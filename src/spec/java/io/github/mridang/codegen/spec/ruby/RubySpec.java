package io.github.mridang.codegen.spec.ruby;

import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;

@Tag("ruby")
interface RubySpec extends LanguageSpec {

  @Override
  default String getGeneratorName() {
    return "ruby-plus";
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
    return List.of(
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
        /* Without a lockfile Bundler downloads the RubyGems index, about 25 MB, on every run. Its
         * user home holds the index cache, so it lives in the cached folder and the next run only
         * asks for what changed. */
        "BUNDLE_USER_HOME", "/root/.cache/ruby/bundle",
        "RUBOCOP_CACHE_ROOT", "/root/.cache/ruby/rubocop");
  }
}

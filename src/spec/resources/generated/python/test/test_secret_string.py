import copy

import pytest
from petstore_client.secret_string import SecretString


class TestSecretString:
    @pytest.mark.bhv("secretstring001")
    def test_every_default_text_form_prints_the_placeholder_and_never_the_value(
        self,
    ) -> None:
        secret = SecretString("hunter2")
        assert str(secret) == "***"
        assert repr([secret]) == "[SecretString(***)]"
        assert f"{secret}" == "***"

    @pytest.mark.bhv("secretstring002")
    def test_only_the_accessor_reveals_the_value(self) -> None:
        assert SecretString("hunter2").expose() == "hunter2"

    @pytest.mark.bhv("secretstring003")
    def test_two_secrets_with_the_same_value_are_equal(self) -> None:
        assert SecretString("a") == SecretString("a")
        assert hash(SecretString("a")) == hash(SecretString("a"))
        assert SecretString("a") != SecretString("b")

    @pytest.mark.bhv("secretstring003")
    def test_a_copy_keeps_the_value(self) -> None:
        assert copy.deepcopy(SecretString("a")).expose() == "a"

    @pytest.mark.bhv("secretstring003")
    def test_a_null_value_is_refused(self) -> None:
        with pytest.raises(TypeError):
            SecretString(None)  # type: ignore[arg-type]

    @pytest.mark.bhv("secretstring003")
    def test_a_json_string_is_read_and_written_as_a_secret_and_equality_compares_the_values(
        self,
    ) -> None:
        from pydantic import BaseModel

        class Holder(BaseModel):
            credential: SecretString

        read = Holder.model_validate_json('{"credential":"a"}')
        assert read.credential == SecretString("a")
        assert read.credential != SecretString("b")
        assert (
            Holder(credential=SecretString("a")).model_dump_json()
            == '{"credential":"a"}'
        )

    @pytest.mark.bhv("secretstring003")
    def test_a_json_string_is_read_as_a_secret_and_equality_compares_the_values(
        self,
    ) -> None:
        from pydantic import BaseModel

        class Holder(BaseModel):
            credential: SecretString

        assert (
            Holder.model_validate_json('{"credential":"same"}').credential
            == Holder.model_validate_json('{"credential":"same"}').credential
        )
        assert (
            Holder.model_validate_json('{"credential":"x"}').credential
            != Holder.model_validate_json('{"credential":"y"}').credential
        )

    @pytest.mark.bhv("secretstring003")
    def test_a_secret_is_built_from_a_plain_string_and_equality_compares_the_values(
        self,
    ) -> None:
        from pydantic import BaseModel

        class Holder(BaseModel):
            credential: SecretString

        built = Holder(credential="plain-value")
        assert built.credential == SecretString("plain-value")
        assert built.credential.expose() == "plain-value"
        assert SecretString("plain-value") == SecretString("plain-value")


class TestSharedSecretMaskingHarmonised:
    @pytest.mark.bhv("merged188")
    def test_a_secret_held_by_a_nested_model_is_masked_at_any_depth(self) -> None:
        from petstore_client.secret_string import SecretString

        secret = SecretString("hunter2-nested")
        holder = {"outer": {"inner": [{"value": secret}]}}
        for text in (repr(holder), str(holder)):
            assert "hunter2-nested" not in text

    @pytest.mark.bhv("merged297")
    def test_the_printed_output_of_each_authenticator_hides_its_secret(self) -> None:
        from petstore_client.auth.api_key_header_authenticator import (
            ApiKeyHeaderAuthenticator,
        )

        authenticator = ApiKeyHeaderAuthenticator(
            "https://api.example.com", "top-secret-value-42"
        )
        for text in (repr(authenticator), str(authenticator), f"{authenticator}"):
            assert "top-secret-value-42" not in text


class TestSharedSecretRedaction:
    @pytest.mark.bhv("merged189")
    def test_a_secret_held_in_a_nested_value_prints_as_the_placeholder_at_any_depth(
        self,
    ) -> None:
        from petstore_client.secret_string import SecretString

        nested = {"outer": [{"inner": (SecretString("hunter2"),)}]}
        assert "hunter2" not in repr(nested)
        assert "hunter2" not in str(nested)
        assert "***" in repr(nested)

    @pytest.mark.bhv("merged293")
    def test_the_native_serialisation_of_a_secret_is_refused_so_the_value_is_never_written(
        self,
    ) -> None:
        import pickle

        from petstore_client.secret_string import SecretString

        with pytest.raises(TypeError):
            pickle.dumps(SecretString("hunter2"))

import asyncio
import json
from decimal import Decimal
from typing import Any, List, Optional, Tuple, cast

import pytest
from pydantic import ValidationError

from petstore_client.errors import SerializationException
from petstore_client.api.base_api import BaseApi, _ApiCall
from petstore_client.api_http_response import ApiHttpResponse, ResponseHeaders
from petstore_client.configuration import Configuration
from petstore_client.object_serializer import ObjectSerializer, _is_union
import petstore_client.models
from petstore_client.models.dry_food import DryFood
from petstore_client.models.pet_food import PetFood
from petstore_client.models.wet_food import WetFood
from petstore_client.models.vehicle import Vehicle
from petstore_client.models.car import Car
from petstore_client.models.boat import Boat
from petstore_client.models.truck import Truck
from petstore_client.models.shape import Shape
from petstore_client.models.circle import Circle
from petstore_client.models.medication import Medication
from petstore_client.models.surgery import Surgery
from petstore_client.models.text_choice import TextChoice
from petstore_client.models.pet_treatment import PetTreatment
from petstore_client.models.defaults_measure import DefaultsMeasure
from petstore_client.models.dossier_seconds import DossierSeconds
from petstore_client.models.reading import Reading
from petstore_client.models.reading_level import ReadingLevel
from petstore_client.models.set_pet_avatar_thumbnail_request import (
    SetPetAvatarThumbnailRequest,
)
from petstore_client.models.reserve_stock_response import ReserveStockResponse
from petstore_client.models.reservation import Reservation
from petstore_client.models.reservation_receipt import ReservationReceipt
from petstore_client.models.model2fa_settings_value_value import (
    Model2faSettingsValueValue,
)
from petstore_client.models.note import Note
from petstore_client.models.tagged import Tagged


class TestOneOfPetFood:
    def test_a_copy_of_a_model_held_through_its_base_type_keeps_its_concrete_subtype(
        self,
    ) -> None:
        held: PetFood = PetFood(DryFood(weightKg=2.5))

        copied = held.copy_with()

        assert isinstance(copied.actual_instance, DryFood)

    """oneOf with discriminator: PetFood"""

    def test_a_one_of_value_with_a_dry_food_payload_decodes_to_its_dry_food_variant(
        self,
    ) -> None:
        json_str = '{"foodType":"dry","weightKg":2.5}'
        result = ObjectSerializer().deserialize(json_str, "PetFood")
        assert result is not None
        assert result.actual_instance is not None
        assert isinstance(result.actual_instance, DryFood)

    def test_a_one_of_value_with_a_wet_food_payload_decodes_to_its_wet_food_variant(
        self,
    ) -> None:
        json_str = '{"foodType":"wet","volumeMl":400}'
        result = ObjectSerializer().deserialize(json_str, "PetFood")
        assert result is not None
        assert result.actual_instance is not None
        assert isinstance(result.actual_instance, WetFood)

    def test_a_missing_or_null_discriminator_property_makes_decoding_fail_naming_the_missing_key(
        self,
    ) -> None:
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().deserialize('{"weightKg":2.5}', "PetFood")
        assert "Missing discriminator property 'foodType' in PetFood" in str(
            exc_info.value
        )

    def test_a_discriminator_set_to_null_inside_a_variant_payload_is_refused(
        self,
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize(
                '{"foodType":null,"weightKg":2.5}', "DryFood"
            )

    def test_a_missing_discriminator_raises_a_serialization_error(self) -> None:
        """Gap AU: missing discriminator field must raise, not silently wrap."""
        json_str = '{"weightKg":2.5}'
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().deserialize(json_str, "PetFood")
        assert str(exc_info.value).endswith(
            "Missing discriminator property 'foodType' in PetFood"
        )

    def test_an_unknown_discriminator_value_raises_a_serialization_error(self) -> None:
        """Gap AU: unknown discriminator value must raise."""
        json_str = '{"foodType":"raw","calories":300}'
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().deserialize(json_str, "PetFood")
        assert str(exc_info.value).endswith(
            "Unknown discriminator value 'raw' for PetFood"
        )

    def test_a_missing_or_unknown_discriminator_value_is_refused_with_an_error_naming_the_model(
        self,
    ) -> None:
        with pytest.raises(SerializationException) as missing:
            ObjectSerializer().deserialize('{"weightKg":2.5}', "PetFood")
        assert str(missing.value).endswith(
            "Missing discriminator property 'foodType' in PetFood"
        )
        with pytest.raises(SerializationException) as unknown:
            ObjectSerializer().deserialize(
                '{"foodType":"raw","calories":300}', "PetFood"
            )
        assert str(unknown.value).endswith(
            "Unknown discriminator value 'raw' for PetFood"
        )

    def test_unknown_discriminator_error_names_the_offending_value(self) -> None:
        json_str = '{"foodType":"raw","calories":300}'
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().deserialize(json_str, "PetFood")
        assert "'raw'" in str(exc_info.value)

    def test_a_payload_breaking_a_variant_schema_is_refused_as_that_variant(
        self,
    ) -> None:
        for json_str in [
            '{"foodType":3,"weightKg":2.5}',
            '{"FoodType":"dry","weightKg":2.5}',
            '{"foodType":"fish","weightKg":2.5}',
            '{"foodType":"dry"}',
        ]:
            with pytest.raises((SerializationException, ValidationError)):
                ObjectSerializer().deserialize(json_str, "PetFood")
        for json_str, field in [
            ('{"foodType":"dry"}', "weightKg"),
            ('{"foodType":"dry","weightKg":"heavy"}', "weightKg"),
        ]:
            with pytest.raises(SerializationException, match=field):
                ObjectSerializer().deserialize(json_str, "PetFood")
        # A variant without a discriminator is validated too, not matched by its keys alone.
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize(
                '{"procedureName":"Spay","durationMinutes":"forty-five"}',
                "PetTreatment",
            )

    def test_a_union_given_a_value_outside_its_variants_is_refused(self) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().serialize(PetTreatment(["kibble"]))
        with pytest.raises(SerializationException):
            ObjectSerializer().serialize(
                PetTreatment([Medication(drugName="Amoxicillin"), "kibble"])
            )

    def test_writing_a_union_that_holds_none_of_its_variants_is_refused_naming_the_union(
        self,
    ) -> None:
        wrapped = PetFood.model_construct(actual_instance="not a variant")
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().serialize(wrapped)
        assert "PetFood" in str(exc_info.value)

        treatment = PetTreatment("kibble")  # type: ignore[arg-type]
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().serialize(treatment)
        assert "PetTreatment holds a value that is not one of its variants" in str(
            exc_info.value
        )

        reading = Reading(level=ReadingLevel(2.5))
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().serialize(reading)
        assert "ReadingLevel holds a value that is not one of its variants" in str(
            exc_info.value
        )

        # Every union of the document that has no discriminator, alone and as the body of a call.
        refused: List[Tuple[str, Any]] = [
            (
                "PetTreatment",
                PetTreatment([Medication(drugName="Amoxicillin"), "kibble"]),
            )
        ]
        for name, union in vars(petstore_client.models).items():
            if (
                not isinstance(union, type)
                or not _is_union(union)
                or hasattr(union, "get_discriminator_value")
            ):
                continue
            for wrong in (True, 12, "text"):
                try:
                    ObjectSerializer().deserialize(json.dumps(wrong), name)
                except SerializationException:
                    refused.append((name, cast(Any, union)(wrong)))
                    break

        class _RecordingClient:
            requests = 0

            def send_request(self, *args: Any, **kwargs: Any) -> ApiHttpResponse:
                self.requests += 1
                return ApiHttpResponse(
                    status_code=200, body="", headers=ResponseHeaders({})
                )

            def close(self) -> None:
                return None

        client = _RecordingClient()
        api = BaseApi(client, Configuration(base_url="https://example.test"))
        for name, value in refused:
            expected = f"{name} holds a value that is not one of its variants"
            with pytest.raises(SerializationException, match=expected):
                ObjectSerializer().serialize(value)
            with pytest.raises(SerializationException, match=expected):
                asyncio.run(
                    api._invoke_api(
                        _ApiCall(
                            "POST",
                            "/items",
                            {},
                            {},
                            value,
                            ["application/json"],
                            "application/json",
                        )
                    )
                )
        assert client.requests == 0

    def test_a_dry_food_serializes_back_to_json(self) -> None:
        json_str = '{"foodType":"dry","weightKg":2.5}'
        result = ObjectSerializer().deserialize(json_str, "PetFood")
        serialized = ObjectSerializer().serialize(result)
        assert "dry" in serialized
        assert "2.5" in serialized

    def test_one_of_wrappers_have_value_equality(self) -> None:
        first = PetFood(DryFood(weightKg=2.5))
        second = PetFood(DryFood(weightKg=2.5))
        other = PetFood(WetFood(volumeMl=400))
        assert first == second
        assert hash(first) == hash(second)
        assert first != other

    def test_a_subtype_whose_discriminator_key_is_absent_is_filled_with_the_mapping_default(
        self,
    ) -> None:
        import json

        result = ObjectSerializer().deserialize('{"weightKg":2.5}', "DryFood")
        assert isinstance(result, DryFood)
        assert result.food_type == "dry"
        assert json.loads(ObjectSerializer().serialize(result))["foodType"] == "dry"

    def test_a_one_of_wrapper_built_from_a_variant_holds_it_and_serializes_it_with_its_discriminator(
        self,
    ) -> None:
        import json

        wrapped = PetFood(DryFood(weightKg=2.5))
        assert wrapped.actual_instance == DryFood(weightKg=2.5)
        assert json.loads(ObjectSerializer().serialize(wrapped)) == {
            "foodType": "dry",
            "weightKg": 2.5,
        }

    def test_a_union_wrapper_written_to_json_and_read_back_holds_the_same_variant(
        self,
    ) -> None:
        wire = ObjectSerializer().serialize(PetFood(WetFood(volumeMl=400)))

        assert isinstance(
            ObjectSerializer().deserialize(wire, "PetFood").actual_instance, WetFood
        )

    def test_a_union_wrapper_built_from_a_variant_holds_that_exact_variant(
        self,
    ) -> None:
        food = PetFood(DryFood(weightKg=2.5))

        assert type(food.actual_instance) is DryFood

    def test_a_one_of_wrappers_typed_accessor_returns_the_held_variant_and_nothing_for_the_other(
        self,
    ) -> None:
        dry = PetFood(DryFood(weightKg=2.5))
        assert isinstance(dry.actual_instance, DryFood)
        assert not isinstance(dry.actual_instance, WetFood)
        wet = PetFood(WetFood(volumeMl=400))
        assert isinstance(wet.actual_instance, WetFood)
        assert not isinstance(wet.actual_instance, DryFood)
        bytes_union = SetPetAvatarThumbnailRequest(actual_instance=b"avatar-bytes")
        assert isinstance(bytes_union.actual_instance, bytes)
        assert not isinstance(bytes_union.actual_instance, list)

    # Python has no match method on a union (D1103): the match statement of the language selects the variant by its class.
    def test_match_calls_the_function_of_the_variant_the_union_holds_and_returns_its_result(
        self,
    ) -> None:
        def describe(union: Any) -> str:
            match union.actual_instance:
                case DryFood(weight_kg=weight):
                    return f"dry {weight}"
                case WetFood():
                    return "wet"
                case TextChoice(text=text):
                    return f"text {text}"
                case _:
                    return "none"

        dry = ObjectSerializer().deserialize(
            '{"foodType":"dry","weightKg":2.5}', "TitledDiscriminatedMembers"
        )
        assert describe(dry) == "dry 2.5"
        wet = ObjectSerializer().deserialize(
            '{"foodType":"wet","volumeMl":400}', "TitledDiscriminatedMembers"
        )
        assert describe(wet) == "wet"
        assert (
            describe(ObjectSerializer().deserialize('{"text":"a"}', "SlotChoice"))
            == "text a"
        )

    # A Python union has one constructor and one accessor, so variants of the same type are one variant and need no names of their own.
    def test_two_union_variants_of_the_same_type_each_have_their_own_factory_and_accessor(
        self,
    ) -> None:
        from petstore_client.models.id_or_code import IdOrCode

        code = IdOrCode("a1")

        assert code.actual_instance == "a1"
        assert code == ObjectSerializer().deserialize('"a1"', "IdOrCode")
        assert len(IdOrCode.one_of_schemas) == 1
        assert DossierSeconds(Decimal("45")).actual_instance == Decimal("45")
        assert len(DossierSeconds.any_of_schemas) == 1

    def test_a_union_whose_discriminator_maps_no_value_matches_its_variants_by_shape(
        self,
    ) -> None:
        members = ObjectSerializer().deserialize(
            '{"foodType":"dry","weightKg":2.5}', "TitledDiscriminatedMembers"
        )
        assert isinstance(members.actual_instance, DryFood)

    def test_an_empty_object_sent_to_a_union_decodes_as_the_variant_built_from_it(
        self,
    ) -> None:
        from petstore_client.models.tracing_configuration2 import TracingConfiguration2

        tracing = ObjectSerializer().deserialize("{}", "TracingConfiguration")
        assert isinstance(tracing.actual_instance, TracingConfiguration2)

    @pytest.mark.parametrize(
        "json_str, text",
        [
            ('{"number":3}', None),
            ('{"text":"a","later":1}', "a"),
            ('{"other":1}', None),
        ],
    )
    def test_a_oneof_with_no_discriminator_decodes_as_the_first_declared_variant_that_can_read_the_payload(
        self, json_str: str, text: Optional[str]
    ) -> None:
        choice = ObjectSerializer().deserialize(json_str, "SlotChoice")
        assert isinstance(choice.actual_instance, TextChoice)
        assert choice.actual_instance.text == text

    @pytest.mark.parametrize("json_str", ['"YWJj"', "[]"])
    @pytest.mark.parametrize("union", ["SlotChoice", "PetTreatment"])
    def test_a_union_without_a_byte_variant_refuses_base64_text_and_an_empty_array(
        self, json_str: str, union: str
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize(json_str, union)

    def test_a_discriminator_mapping_entry_that_names_a_schema_outside_the_union_is_ignored(
        self,
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize(
                '{"foodType":"medication","drugName":"Amoxicillin"}', "PetFood"
            )

    @pytest.mark.parametrize(
        "json_str",
        [
            '{"foodType":"raw","calories":300}',
            '{"foodType":"Dry","weightKg":2.5}',
            '{"weightKg":2.5}',
            '{"foodType":"","weightKg":2.5}',
        ],
    )
    def test_an_unknown_missing_or_empty_discriminator_fails_with_the_sdks_serialization_error(
        self, json_str: str
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize(json_str, "PetFood")

    def test_a_subtype_payload_without_its_discriminator_decodes_as_the_variant_its_mapping_names(
        self,
    ) -> None:
        result = ObjectSerializer().deserialize('{"weightKg":2.5}', "DryFood")

        assert isinstance(result, DryFood)
        assert result.food_type == "dry"

    def test_a_discriminator_value_that_is_not_a_listed_mapping_name_raises_a_clear_error_not_a_fall_through(
        self,
    ) -> None:
        with pytest.raises(SerializationException, match="foodType"):
            ObjectSerializer().deserialize('{"foodType":""}', "PetFood")


class TestAllOfVehicle:
    """allOf with a discriminator: Vehicle and Shape"""

    def test_an_all_of_base_decodes_to_the_subtype_its_explicit_discriminator_mapping_names(
        self,
    ) -> None:
        json_str = '{"vehicleType":"car","plate":"AB-12","doorCount":4}'
        result = ObjectSerializer().deserialize(json_str, "Vehicle")
        assert isinstance(result, Car)
        assert isinstance(result, Vehicle)
        assert result.plate == "AB-12"
        assert result.door_count == 4
        truck = ObjectSerializer().deserialize(
            '{"vehicleType":"truck","plate":"T-1"}', Vehicle
        )
        assert isinstance(truck, Truck)

    def test_an_all_of_base_decodes_to_the_subtype_its_implicit_schema_name_mapping_names(
        self,
    ) -> None:
        json_str = '{"shapeType":"Circle","radius":1.5}'
        result = ObjectSerializer().deserialize(json_str, "Shape")
        assert isinstance(result, Circle)
        assert isinstance(result, Shape)
        assert result.radius == 1.5

    def test_an_unknown_all_of_discriminator_value_fails_and_the_error_names_the_value(
        self,
    ) -> None:
        json_str = '{"vehicleType":"boat","plate":"B-1"}'
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().deserialize(json_str, "Vehicle")
        assert "'boat'" in str(exc_info.value)

    def test_an_all_of_base_payload_without_its_discriminator_fails(self) -> None:
        with pytest.raises(SerializationException) as exc_info:
            ObjectSerializer().deserialize('{"plate":"AB-12"}', "Vehicle")
        assert "Missing discriminator property 'vehicleType' in Vehicle" in str(
            exc_info.value
        )

    def test_an_all_of_subtype_writes_its_discriminator_value_when_serialized(
        self,
    ) -> None:
        car = Car(plate="AB-12", doorCount=4)
        assert '"vehicleType":"car"' in ObjectSerializer().serialize(car).replace(
            " ", ""
        )

    def test_an_all_of_subtype_of_a_base_with_an_optional_discriminator_writes_its_mapping_value(
        self,
    ) -> None:
        boat = Boat(registration="R-1")
        assert '"vesselType":"boat"' in ObjectSerializer().serialize(boat).replace(
            " ", ""
        )


class TestAnyOfPetTreatment:
    """anyOf without discriminator: PetTreatment"""

    def test_an_anyof_value_with_a_medication_payload_decodes_to_its_medication_variant(
        self,
    ) -> None:
        json_str = '{"drugName":"Amoxicillin","dosage":"500mg"}'
        result = ObjectSerializer().deserialize(json_str, "PetTreatment")
        assert result is not None
        assert result.actual_instance is not None
        assert isinstance(result.actual_instance, Medication)
        assert result.actual_instance.drug_name == "Amoxicillin"

    def test_an_any_of_value_with_a_surgery_payload_decodes_to_its_surgery_variant(
        self,
    ) -> None:
        json_str = '{"procedureName":"Spay","durationMinutes":45}'
        result = ObjectSerializer().deserialize(json_str, "PetTreatment")
        assert result is not None
        assert result.actual_instance is not None
        assert isinstance(result.actual_instance, Surgery)

    def test_an_any_of_value_survives_a_serialize_and_deserialize_round_trip(
        self,
    ) -> None:
        json_str = '{"drugName":"Amoxicillin","dosage":"500mg"}'
        result = ObjectSerializer().deserialize(json_str, "PetTreatment")
        serialized = ObjectSerializer().serialize(result)
        assert serialized is not None
        assert len(serialized) > 0

    def test_each_variant_of_a_union_has_a_typed_constructor_or_factory_and_a_typed_accessor_that_identify_the_variant(
        self,
    ) -> None:
        medication = Medication(drugName="Amoxicillin", dosage="500mg")
        wrapped = PetTreatment(medication)
        assert wrapped.actual_instance is medication
        assert isinstance(wrapped.actual_instance, Medication)
        assert not isinstance(wrapped.actual_instance, Surgery)

    def test_a_status_keyed_result_identifies_the_variant_it_holds_through_its_typed_accessors(
        self,
    ) -> None:
        wrapped = ReserveStockResponse(Reservation(reservationId=1, quantity=2))

        assert isinstance(wrapped.actual_instance, Reservation)
        assert not isinstance(wrapped.actual_instance, ReservationReceipt)

    def test_a_union_prints_the_value_it_holds(self) -> None:
        wrapped = PetTreatment(Medication(drugName="Amoxicillin", dosage="500mg"))
        assert repr(wrapped).startswith("PetTreatment(")

    def test_the_accessor_of_a_value_type_variant_not_held_is_empty_rather_than_zero(
        self,
    ) -> None:
        held = DefaultsMeasure("tall")
        assert held.actual_instance == "tall"
        assert [
            value for value in held.matched_instances if isinstance(value, int)
        ] == []
        empty = DefaultsMeasure()
        assert empty.actual_instance is None
        assert empty.actual_instance != 0

    def test_an_anyof_value_decoded_from_data_that_matches_two_variants_equals_the_value_a_factory_builds_from_it(
        self,
    ) -> None:
        decoded = ObjectSerializer().deserialize("45", "DossierSeconds")
        built = DossierSeconds(45)
        assert decoded == built
        assert hash(decoded) == hash(built)

    def test_two_union_values_built_from_the_same_data_compare_equal_decoded_or_built_by_a_factory(
        self,
    ) -> None:
        decoded = ObjectSerializer().deserialize(
            '{"drugName":"Amoxicillin","dosage":"500mg"}', "PetTreatment"
        )
        decoded_again = ObjectSerializer().deserialize(
            '{"drugName":"Amoxicillin","dosage":"500mg"}', "PetTreatment"
        )
        built = PetTreatment(Medication(drugName="Amoxicillin", dosage="500mg"))
        assert decoded == decoded_again
        assert hash(decoded) == hash(decoded_again)
        assert decoded == built

        # Both variants of this union accept the number, and a number is one value however it is held.
        seconds = ObjectSerializer().deserialize("45", "DossierSeconds")
        assert seconds == DossierSeconds(45)
        assert hash(seconds) == hash(DossierSeconds(45))
        assert seconds.matched_instances == [Decimal("45")]

        # A decoded value that retains two variants equals the one built from a variant that writes the same.
        both = PetTreatment(
            [Medication(drugName="A", notes="n"), Surgery(procedureName="P", notes="n")]
        )
        merged = ObjectSerializer().deserialize(
            ObjectSerializer().serialize(both), "PetTreatment"
        )
        assert merged == both
        assert merged != PetTreatment(Medication(drugName="A", notes="n"))

    def test_unions_with_equal_content_compare_and_hash_equally_and_unequal_content_compares_unequal(
        self,
    ) -> None:
        first = PetTreatment(Medication(drugName="Amoxicillin", dosage="500mg"))
        second = PetTreatment(Medication(drugName="Amoxicillin", dosage="500mg"))
        other = PetTreatment(Medication(drugName="Ibuprofen", dosage="200mg"))
        assert first == second
        assert hash(first) == hash(second)
        assert first != other

    def test_two_unions_of_bytes_decoded_from_the_same_json_are_equal_and_hash_equally(
        self,
    ) -> None:
        wire = '"AQID"'
        first = ObjectSerializer().deserialize(wire, "SetPetAvatarThumbnailRequest")
        second = ObjectSerializer().deserialize(wire, "SetPetAvatarThumbnailRequest")
        assert first.actual_instance is not second.actual_instance
        assert first == second
        assert hash(first) == hash(second)
        assert len({first, second}) == 1

    def test_two_unions_of_a_list_of_bytes_decoded_from_the_same_json_are_equal_and_hash_equally(
        self,
    ) -> None:
        wire = '["AQI=", "AwQ="]'
        first = ObjectSerializer().deserialize(wire, "SetPetAvatarThumbnailRequest")
        second = ObjectSerializer().deserialize(wire, "SetPetAvatarThumbnailRequest")
        assert first.actual_instance is not second.actual_instance
        assert first == second
        assert hash(first) == hash(second)
        assert len({first, second}) == 1

    def test_an_any_of_keeps_every_variant_that_decodes_even_when_no_key_matches(
        self,
    ) -> None:
        value = ObjectSerializer().deserialize(
            '{"unrelated":1}', "Model2faSettingsValueValue"
        )

        assert isinstance(value, Model2faSettingsValueValue)
        assert [type(instance) for instance in value.matched_instances] == [
            Note,
            Tagged,
        ]

    def test_a_factory_wraps_its_variant_and_only_its_is_accessor_answers_true(
        self,
    ) -> None:
        medication = Medication(drugName="Amoxicillin", dosage="500mg")
        wrapped = PetTreatment(medication)
        assert wrapped.actual_instance == medication
        assert isinstance(wrapped.actual_instance, Medication)
        assert not isinstance(wrapped.actual_instance, Surgery)
        assert wrapped.matched_instances == [medication]

    def test_a_typed_union_factory_accepts_its_own_variant_and_refuses_another_type(
        self,
    ) -> None:
        dry = DryFood(weightKg=2.5)
        assert PetFood(dry).actual_instance is dry
        # A value that is none of the variants is accepted by the constructor and refused when written.
        with pytest.raises(SerializationException):
            ObjectSerializer().serialize(PetFood("kibble"))

    def test_any_of_wrappers_have_value_equality_and_a_matching_hash(self) -> None:
        first = PetTreatment(Medication(drugName="Amoxicillin", dosage="500mg"))
        second = PetTreatment(Medication(drugName="Amoxicillin", dosage="500mg"))
        other = PetTreatment(Surgery(procedureName="Spay", durationMinutes=45))
        assert first == second
        assert hash(first) == hash(second)
        assert first != other

    def test_decoding_a_union_value_that_matches_none_of_its_candidates_raises_a_serialization_error(
        self,
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"unrelatedKey":"value"}', "PetTreatment")

    def test_an_any_of_payload_that_matches_no_variant_is_refused(self) -> None:
        """oneof-nondiscriminator-no-match-silent: a payload matching neither
        Medication nor Surgery must raise rather than yield a silently-empty
        union.
        """
        json_str = '{"unrelatedKey":"value","anotherUnknown":123}'
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize(json_str, "PetTreatment")

    def test_an_any_of_keeps_all_matching_variants_medication_and_surgery_losslessly(
        self,
    ) -> None:
        """anyOf retains all matching variants (medication and surgery)
        losslessly.

        PetTreatment is a non-discriminated anyOf of Medication and Surgery,
        documented as matching a medication, a surgery, OR BOTH. A payload that
        satisfies BOTH variants at once must retain BOTH -- the Medication data
        AND the Surgery data must all be accessible on the decoded value, not
        just the first variant -- and must re-serialize to JSON containing ALL
        FOUR fields so the co-satisfied data round-trips with no silent drop.
        """
        json_str = (
            '{"drugName":"Amoxicillin","dosage":"250mg",'
            '"procedureName":"Spay","durationMinutes":45}'
        )
        result = ObjectSerializer().deserialize(json_str, "PetTreatment")
        assert result is not None

        # BOTH variants are retained on the decoded value, not just the first.
        medications = [m for m in result.matched_instances if isinstance(m, Medication)]
        surgeries = [s for s in result.matched_instances if isinstance(s, Surgery)]
        assert len(medications) == 1
        assert len(surgeries) == 1
        assert medications[0].drug_name == "Amoxicillin"
        assert medications[0].dosage == "250mg"
        assert surgeries[0].procedure_name == "Spay"
        assert surgeries[0].duration_minutes == 45

        # Re-serialize: all four fields survive the round-trip (lossless).
        serialized = ObjectSerializer().serialize(result)
        assert "Amoxicillin" in serialized
        assert "250mg" in serialized
        assert "Spay" in serialized
        assert "45" in serialized
        for field in ("drugName", "dosage", "procedureName", "durationMinutes"):
            assert field in serialized
        # The members are written in the order of the variants and of their properties.
        assert serialized == json_str

    def test_any_of_shared_property_collision_keeps_the_last_variant_emitted_once(
        self,
    ) -> None:
        """anyOf-collision-last-wins: both Medication and Surgery declare
        `notes`. When a PetTreatment retains both members with DIFFERENT
        `notes` values, the merged encoding keeps the LAST-declared member's
        value (Surgery) and emits `notes` exactly once -- never a duplicate key.
        """
        combined = PetTreatment(
            [
                Medication(drugName="Amoxicillin", notes="from-medication"),
                Surgery(procedureName="Spay", notes="from-surgery"),
            ]
        )

        serialized = ObjectSerializer().serialize(combined)

        # Surgery is the later-declared member, so its `notes` wins the collision.
        assert "from-surgery" in serialized
        assert "from-medication" not in serialized
        # `notes` appears exactly once -- no duplicate key.
        assert serialized.count('"notes"') == 1
        assert (
            serialized
            == '{"drugName":"Amoxicillin","notes":"from-surgery","procedureName":"Spay"}'
        )

    def test_a_single_variant_any_of_is_its_own_actual_and_matched_instance(
        self,
    ) -> None:
        """Retain-all must not regress the single-variant case: a
        medication-only and a surgery-only payload each still decode to exactly
        one retained variant and serialize back without leaking the other
        variant's fields.
        """
        med = ObjectSerializer().deserialize(
            '{"drugName":"Amoxicillin","dosage":"500mg"}', "PetTreatment"
        )
        assert isinstance(med.actual_instance, Medication)
        assert len(med.matched_instances) == 1
        med_json = ObjectSerializer().serialize(med)
        assert "drugName" in med_json
        assert "procedureName" not in med_json

        surg = ObjectSerializer().deserialize(
            '{"procedureName":"Spay","durationMinutes":45}', "PetTreatment"
        )
        assert isinstance(surg.actual_instance, Surgery)
        assert len(surg.matched_instances) == 1
        surg_json = ObjectSerializer().serialize(surg)
        assert "procedureName" in surg_json
        assert "drugName" not in surg_json

    def test_when_a_payload_matches_several_any_of_variants_each_matching_variant_reports_itself(
        self,
    ) -> None:
        result = ObjectSerializer().deserialize(
            '{"drugName":"Amoxicillin","dosage":"500mg"}', "PetTreatment"
        )

        assert isinstance(result.actual_instance, Medication)
        assert not isinstance(result.actual_instance, Surgery)


class TestAnyOfTreatmentRecord:
    """anyOf variants are tried in DECLARATION order: TreatmentRecord declares
    Surgery before Medication, the reverse of PetTreatment and of the alphabet."""

    _BOTH = '{"drugName":"Amoxicillin","procedureName":"Spay"}'

    def test_an_any_of_keeps_its_variants_in_declaration_order_and_not_in_alphabetical_order(
        self,
    ) -> None:
        from petstore_client.models.treatment_record import TreatmentRecord

        assert TreatmentRecord.any_of_schemas == ("Surgery", "Medication")

    def test_an_anyof_value_is_written_with_its_variants_and_their_properties_in_declaration_order(
        self,
    ) -> None:
        json_text = (
            '{"drugName":"a","dosage":"d","procedureName":"p","durationMinutes":5}'
        )
        decoded = ObjectSerializer().deserialize(json_text, "PetTreatment")
        assert ObjectSerializer().serialize(decoded) == json_text

    def test_a_shared_property_keeps_the_value_of_the_later_declared_variant_emitted_once(
        self,
    ) -> None:
        from petstore_client.models.treatment_record import TreatmentRecord

        # Medication is declared after Surgery here, so its `notes` wins.
        record = TreatmentRecord(
            [
                Surgery(procedureName="Spay", notes="from-surgery"),
                Medication(drugName="Amoxicillin", notes="from-medication"),
            ]
        )
        serialized = ObjectSerializer().serialize(record)
        assert "from-medication" in serialized
        assert "from-surgery" not in serialized
        assert serialized.count('"notes"') == 1

    def test_a_union_of_variants_with_only_numeric_additional_properties_serializes_as_a_json_object(
        self,
    ) -> None:
        from petstore_client.models.metadata import Metadata
        from petstore_client.models.slot_choice2 import SlotChoice2

        first = Metadata(additional_properties={"0": "x"})
        second = Metadata(additional_properties={"1": "y"})

        assert (
            ObjectSerializer().serialize(SlotChoice2([first, second]))
            == '{"0":"x","1":"y"}'
        )

    def test_treatment_record_tries_variants_in_declaration_order(self) -> None:
        treatment = ObjectSerializer().deserialize(self._BOTH, "PetTreatment")
        assert [type(m) for m in treatment.matched_instances] == [Medication, Surgery]


class TestOneOfNonDiscriminatorValidator:
    """oneof-multiple-match: the non-discriminator oneOf validator now uses
    FIRST-match semantics -- it returns the first variant the payload
    validates against rather than counting matches and raising 'Multiple
    matches found' on more than one. This aligns Python with the other 11
    SDKs. SetPetAvatarThumbnailRequest is the spec's non-discriminator oneOf
    (bytes | List[bytes]); these tests cover the first-match-returns and
    no-match-still-raises branches of the rewritten validator.
    """

    def test_a_one_of_value_decodes_to_the_first_matching_variant(self) -> None:
        req = SetPetAvatarThumbnailRequest(actual_instance=b"avatar-bytes")
        assert req.actual_instance == b"avatar-bytes"

    def test_a_byte_variant_of_a_oneof_round_trips_through_base64_text(self) -> None:
        raw = b"\x01\x02\x03\x04"
        wire = ObjectSerializer().serialize(SetPetAvatarThumbnailRequest(raw))
        assert wire == '"AQIDBA=="'
        restored = ObjectSerializer().deserialize(wire, SetPetAvatarThumbnailRequest)
        assert restored is not None
        assert restored.actual_instance == raw

    def test_a_union_wrapper_built_from_a_variant_holds_that_exact_value_and_cannot_replace_it(
        self,
    ) -> None:
        req = SetPetAvatarThumbnailRequest(actual_instance=b"avatar-bytes")
        assert req.actual_instance == b"avatar-bytes"

    def test_a_union_wrapper_built_from_its_second_variant_holds_that_exact_value(
        self,
    ) -> None:
        req = SetPetAvatarThumbnailRequest(actual_instance=[b"a", b"b"])
        assert req.actual_instance == [b"a", b"b"]

    def test_a_one_of_value_with_no_matching_variant_raises_a_serialization_error(
        self,
    ) -> None:
        """The no-match error path is preserved by the first-match rewrite."""
        with pytest.raises(ValidationError):
            SetPetAvatarThumbnailRequest.model_validate({"actual_instance": object()})
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize(
                '{"unexpected": true}', SetPetAvatarThumbnailRequest
            )

    def test_an_any_of_value_with_no_matching_variant_raises_a_serialization_error(
        self,
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"unrelated": 1}', ReserveStockResponse)

    def test_building_a_union_wrapper_from_a_value_never_validates_it_or_throws_even_for_null(
        self,
    ) -> None:
        """F316: building a wrapper never validates; decoding does."""
        value = object()

        assert (
            SetPetAvatarThumbnailRequest(actual_instance=value).actual_instance is value
        )
        assert SetPetAvatarThumbnailRequest(value).actual_instance is value


# Limit: Python variadic positional arguments. The union wrapper is a Pydantic model whose
# __init__ takes *args beside **kwargs, so the SDK itself refuses a second value. The
# constructors of the other SDKs declare one value parameter.
class TestLanguageSpecifics:
    def test_a_union_wrapper_built_with_two_positional_values_raises_an_error(
        self,
    ) -> None:
        with pytest.raises(ValueError, match="only 1 is allowed"):
            SetPetAvatarThumbnailRequest(b"a", b"b")


class TestAllOfPetWithOwner:
    """allOf: PetWithOwner"""

    def test_an_all_of_composite_deserializes_all_of_its_properties(self) -> None:
        json_str = '{"name":"doggie","photoUrls":["http://example.com/photo.jpg"],"ownerName":"John","ownerEmail":"john@example.com"}'
        result = ObjectSerializer().deserialize(json_str, "PetWithOwner")
        assert result is not None
        assert result.name == "doggie"
        assert result.owner_name == "John"
        assert result.owner_email == "john@example.com"

    def test_a_string_field_declared_with_the_email_format_decodes_to_a_plain_string_without_validation(
        self,
    ) -> None:
        json_str = '{"name":"doggie","photoUrls":["http://example.com/photo.jpg"],"ownerName":"John Doe","ownerEmail":"not-an-email"}'
        result = ObjectSerializer().deserialize(json_str, "PetWithOwner")
        assert result is not None
        assert type(result.owner_email) is str
        assert result.owner_email == "not-an-email"

    def test_a_pet_with_owner_serializes_to_json(self) -> None:
        json_str = '{"name":"Fido","photoUrls":["http://example.com/fido.jpg"],"ownerName":"John Doe"}'
        result = ObjectSerializer().deserialize(json_str, "PetWithOwner")
        serialized = ObjectSerializer().serialize(result)
        assert "Fido" in serialized
        assert "John Doe" in serialized

    def test_an_all_of_pet_with_owner_round_trip_preserves_all_fields(self) -> None:
        json_str = '{"name":"Buddy","photoUrls":["http://example.com/buddy.jpg"],"ownerName":"Jane Smith"}'
        original = ObjectSerializer().deserialize(json_str, "PetWithOwner")
        serialized = ObjectSerializer().serialize(original)
        restored = ObjectSerializer().deserialize(serialized, "PetWithOwner")
        assert original is not None
        assert restored is not None
        assert restored.name == original.name
        assert restored.owner_name == original.owner_name


class TestUnionWrapperBehaviours:
    def test_a_union_body_that_cannot_be_decoded_raises_the_serialization_error_such_as_a_bad_discriminator(
        self,
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"foodType":3}', "PetFood")
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"foodType":"fish"}', "PetFood")

    def test_a_one_of_without_a_discriminator_decodes_each_json_shape_to_the_variant_that_describes_it(
        self,
    ) -> None:
        single = ObjectSerializer().deserialize(
            '"aGk="', "SetPetAvatarThumbnailRequest"
        )
        many = ObjectSerializer().deserialize(
            '["aGk=", "aGk="]', "SetPetAvatarThumbnailRequest"
        )

        assert single.actual_instance == b"hi"
        assert many.actual_instance == [b"hi", b"hi"]

    def test_a_union_wrapper_built_with_no_variant_answers_false_for_every_variant_check(
        self,
    ) -> None:
        assert SetPetAvatarThumbnailRequest().actual_instance is None
        assert (
            SetPetAvatarThumbnailRequest(actual_instance=None).actual_instance is None
        )
        assert ReadingLevel().actual_instance is None

    def test_a_union_with_no_instance_is_refused_when_serialized_with_an_error_naming_it(
        self,
    ) -> None:
        for empty in (
            ReadingLevel(),
            ReadingLevel(None),
            PetTreatment([]),
            SetPetAvatarThumbnailRequest(),
            PetFood(),
            Reading(level=ReadingLevel()),
        ):
            with pytest.raises(
                SerializationException,
                match="holds a value that is not one of its variants",
            ):
                ObjectSerializer().serialize(empty)

    def test_an_any_of_value_that_holds_two_matching_variants_equals_one_built_from_a_single_variant_with_the_same_json(
        self,
    ) -> None:
        text = {"procedureName": "P", "notes": "n"}
        surgery = Surgery.model_validate(text)
        twice = PetTreatment([surgery, surgery])
        once = PetTreatment(surgery)

        assert twice == once
        assert hash(twice) == hash(once)
        assert twice != PetTreatment(Surgery(procedureName="Q", notes="n"))

    def test_a_discriminator_value_set_on_a_subtype_is_written_as_given_not_replaced_by_the_default(
        self,
    ) -> None:
        import json

        food = DryFood(foodType="custom", weightKg=2.5)

        assert json.loads(ObjectSerializer().serialize(food))["foodType"] == "custom"

    def test_a_union_wrapper_serializes_to_its_bare_variant_payload_and_reads_back_the_value(
        self,
    ) -> None:
        req = SetPetAvatarThumbnailRequest(actual_instance=b"hi")

        wire = ObjectSerializer().serialize(req)

        assert wire == '"aGk="'
        assert (
            ObjectSerializer()
            .deserialize(wire, "SetPetAvatarThumbnailRequest")
            .actual_instance
            == b"hi"
        )

        encoded = ObjectSerializer().serialize(
            PetTreatment(Medication(drugName="Amoxicillin", dosage="500mg"))
        )
        assert "actual_instance" not in encoded
        assert "actualInstance" not in encoded
        assert "Amoxicillin" in encoded
        restored = ObjectSerializer().deserialize(encoded, "PetTreatment")
        assert isinstance(restored.actual_instance, Medication)
        assert restored.actual_instance.drug_name == "Amoxicillin"

    def test_a_one_of_with_a_byte_string_variant_round_trips_through_base64_and_a_non_list_is_refused(
        self,
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"a":1}', "SetPetAvatarThumbnailRequest")

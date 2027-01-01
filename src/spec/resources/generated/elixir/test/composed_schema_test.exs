defmodule PetstoreClient.ComposedSchemaTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.Models.SetPetAvatarThumbnailRequest

  # -- oneOf with discriminator: PetFood --

  describe "oneOf with discriminator PetFood" do
    test "a oneOf value with a dry food payload decodes to its dry food variant" do
      json = ~s({"foodType":"dry","weightKg":2.5})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")

      assert %PetstoreClient.Models.DryFood{} = result
    end

    test "a payload with a discriminator becomes the variant or subtype that the discriminator names" do
      food =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"foodType":"dry","weightKg":2.5}),
          "PetFood"
        )

      vehicle =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"vehicleType":"car","plate":"A1","doorCount":5}),
          "Vehicle"
        )

      assert %PetstoreClient.Models.DryFood{} = food

      assert Jason.decode!(PetstoreClient.ObjectSerializer.serialize(food)) == %{
               "foodType" => "dry",
               "weightKg" => 2.5
             }

      assert %PetstoreClient.Models.Car{} = vehicle
    end

    test "a typed union factory accepts its own variant and refuses another type" do
      dry = %PetstoreClient.Models.DryFood{weight_kg: 2.5, food_type: "dry"}

      assert PetstoreClient.Models.PetFood.from_dry_food(dry) == dry

      error =
        assert_raise ArgumentError, fn -> PetstoreClient.Models.PetFood.from_wet_food(dry) end

      assert error.message == "Expected a WetFood for PetFood, got: #{inspect(dry)}"
    end

    test "a oneOf value with a wet food payload decodes to its wet food variant" do
      json = ~s({"foodType":"wet","volumeMl":400})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")

      assert %PetstoreClient.Models.WetFood{} = result
    end

    test "an unknown discriminator value raises a serialization error" do
      # Gap L: union deserialise with an unmapped discriminator now
      # raises instead of silently returning nil. Aligns Elixir with
      # Python / Swift / Dart / Go / Rust.
      json = ~s({"foodType":"raw","calories":300})

      err =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
        end

      assert err.message ==
               "Failed to deserialize JSON: Unknown discriminator value 'raw' for PetFood"
    end

    test "a missing discriminator raises a serialization error" do
      # A payload omitting the discriminator field entirely cannot route to
      # any variant; the union build raises instead of silently returning nil.
      # Aligns Elixir with Python / Swift / PHP / Ruby / Dart / Rust.
      json = ~s({"weightKg":2.5})

      err =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
        end

      assert err.message ==
               "Failed to deserialize JSON: Missing discriminator property 'foodType' in PetFood"
    end

    test "an array body where a discriminated union is expected raises a serialization error" do
      err =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize("[1,2]", "PetFood")
        end

      assert err.message ==
               "Failed to deserialize JSON: Expected a JSON object for PetFood, got array"
    end

    test "unknown discriminator error names the offending value" do
      # CS4: the error message must surface the offending discriminator value
      # so callers can diagnose server/spec drift.
      json = ~s({"foodType":"raw","calories":300})

      err =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
        end

      assert err.message =~ "raw"
    end

    test "a discriminator set to null inside a variant payload is refused" do
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"foodType":null,"weightKg":2.5}),
          "PetFood"
        )
      end
    end

    test "a union wrapper built from a variant holds that exact variant" do
      dry =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"foodType":"dry","weightKg":2.5}),
          "DryFood"
        )

      assert PetstoreClient.Models.PetFood.from_dry_food(dry) == dry
    end

    test "a union wrapper written to JSON and read back holds the same variant" do
      wrapped =
        PetstoreClient.Models.PetFood.from_wet_food(%PetstoreClient.Models.WetFood{
          volume_ml: 400,
          food_type: "wet"
        })

      json = PetstoreClient.ObjectSerializer.serialize(wrapped)

      assert PetstoreClient.Models.PetFood.wet_food?(
               PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
             )
    end

    test "a status keyed result identifies the variant it holds through its typed accessors" do
      reservation = %PetstoreClient.Models.Reservation{reservation_id: 1, quantity: 2}
      result = PetstoreClient.Models.ReserveStockResponse.from_reservation(reservation)

      assert PetstoreClient.Models.ReserveStockResponse.reservation?(result)
      assert PetstoreClient.Models.ReserveStockResponse.as_reservation(result) == reservation
      assert PetstoreClient.Models.ReserveStockResponse.as_reservation_receipt(result) == nil
    end

    test "two unions of bytes decoded from the same json are equal and hash equally" do
      wire = Base.encode64(<<1, 2, 3>>)
      a = SetPetAvatarThumbnailRequest.build(wire)
      b = SetPetAvatarThumbnailRequest.build(wire)

      assert a == <<1, 2, 3>>
      assert a == b
      assert :erlang.phash2(a) == :erlang.phash2(b)
      assert MapSet.size(MapSet.new([a, b])) == 1
    end

    test "two unions of a list of bytes decoded from the same json are equal and hash equally" do
      wire = [Base.encode64(<<1, 2>>), Base.encode64(<<3, 4>>)]
      a = SetPetAvatarThumbnailRequest.build(wire)
      b = SetPetAvatarThumbnailRequest.build(wire)

      assert a == [<<1, 2>>, <<3, 4>>]
      assert a == b
      assert :erlang.phash2(a) == :erlang.phash2(b)
    end

    test "a DryFood serializes back to JSON" do
      json = ~s({"foodType":"dry","weightKg":2.5})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
      serialized = PetstoreClient.ObjectSerializer.serialize(result)

      assert serialized =~ "dry"
    end

    test "one Of wrappers have value equality" do
      json = ~s({"foodType":"dry","weightKg":2.5})
      first = PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
      second = PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")

      other =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"foodType":"dry","weightKg":3.0}),
          "PetFood"
        )

      assert first == second
      assert :erlang.phash2(first) == :erlang.phash2(second)
      refute first == other
    end

    test "a composed wrapper cannot be reassigned and equal wrappers hash equally" do
      json = ~s({"foodType":"dry","weightKg":2.5})
      food = PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
      again = PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")

      assert %PetstoreClient.Models.DryFood{} = food
      changed = %{food | weight_kg: 3.0}
      assert food.weight_kg == 2.5
      assert changed.weight_kg == 3.0
      assert MapSet.size(MapSet.new([food, again])) == 1
    end

    test "a subtype whose discriminator key is absent is filled with the mapping default" do
      result = PetstoreClient.ObjectSerializer.deserialize(~s({"weightKg":2.5}), "DryFood")

      assert %PetstoreClient.Models.DryFood{} = result
      assert result.food_type == "dry"
    end

    test "a one Of wrapper built from a variant holds it and serializes it with its discriminator" do
      dry = %PetstoreClient.Models.DryFood{weight_kg: 2.5, food_type: "dry"}

      wrapped = PetstoreClient.Models.PetFood.from_dry_food(dry)

      assert wrapped == dry
      assert PetstoreClient.Models.PetFood.dry_food?(wrapped)

      assert Jason.decode!(PetstoreClient.ObjectSerializer.serialize(wrapped))["foodType"] ==
               "dry"
    end

    test "a discriminator value that is not a listed mapping name raises a clear error not a fall through" do
      err =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(
            ~s({"foodType":"","weightKg":2.5}),
            "PetFood"
          )
        end

      assert err.message != ""
    end

    test "each variant of a union has a typed constructor or factory and a typed accessor that identify the variant" do
      dry = %PetstoreClient.Models.DryFood{weight_kg: 2.5, food_type: "dry"}
      wet = %PetstoreClient.Models.WetFood{volume_ml: 400, food_type: "wet"}

      assert PetstoreClient.Models.PetFood.dry_food?(
               PetstoreClient.Models.PetFood.from_dry_food(dry)
             )

      refute PetstoreClient.Models.PetFood.wet_food?(
               PetstoreClient.Models.PetFood.from_dry_food(dry)
             )

      assert PetstoreClient.Models.PetFood.wet_food?(
               PetstoreClient.Models.PetFood.from_wet_food(wet)
             )

      refute PetstoreClient.Models.PetFood.dry_food?(
               PetstoreClient.Models.PetFood.from_wet_food(wet)
             )
    end

    test "two union values built from the same data compare equal decoded or built by a factory" do
      json = ~s({"foodType":"dry","weightKg":2.5})

      built =
        PetstoreClient.Models.PetFood.from_dry_food(%PetstoreClient.Models.DryFood{
          weight_kg: 2.5,
          food_type: "dry"
        })

      assert PetstoreClient.ObjectSerializer.deserialize(json, "PetFood") ==
               PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")

      assert built == PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
    end

    test "a union wrapper serializes to its bare variant payload and reads back the value" do
      medication = %PetstoreClient.Models.Medication{drug_name: "Amoxicillin", dosage: "500mg"}

      encoded =
        PetstoreClient.ObjectSerializer.serialize(
          PetstoreClient.Models.PetTreatment.from_medication(medication)
        )

      # The union emits the bare variant object, not an envelope.
      refute encoded =~ "actualInstance"
      assert encoded =~ "Amoxicillin"

      restored = PetstoreClient.ObjectSerializer.deserialize(encoded, "PetTreatment")
      assert PetstoreClient.Models.PetTreatment.medication?(restored)
      assert PetstoreClient.Models.PetTreatment.as_medication(restored).drug_name == "Amoxicillin"

      dry = %PetstoreClient.Models.DryFood{weight_kg: 2.5, food_type: "dry"}
      wrapped = PetstoreClient.Models.PetFood.from_dry_food(dry)
      json = PetstoreClient.ObjectSerializer.serialize(wrapped)

      assert Jason.decode!(json) == %{"foodType" => "dry", "weightKg" => 2.5}
      assert PetstoreClient.ObjectSerializer.deserialize(json, "PetFood") == wrapped

      raw = SetPetAvatarThumbnailRequest.build("aGk=")
      assert raw == "hi"
      assert SetPetAvatarThumbnailRequest.serialize(raw) == "aGk="

      assert SetPetAvatarThumbnailRequest.build(SetPetAvatarThumbnailRequest.serialize(raw)) ==
               raw
    end

    test "an unknown missing or empty discriminator fails with the SDKs serialization error" do
      for json <- [
            ~s({"foodType":"raw","calories":300}),
            ~s({"weightKg":2.5}),
            ~s({"foodType":"","weightKg":2.5})
          ] do
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
        end
      end
    end

    test "a one of wrappers typed accessor returns the held variant and nothing for the other" do
      dry = %PetstoreClient.Models.DryFood{weight_kg: 2.5, food_type: "dry"}
      wrapped = PetstoreClient.Models.PetFood.from_dry_food(dry)

      assert PetstoreClient.Models.PetFood.as_dry_food(wrapped) == dry
      assert PetstoreClient.Models.PetFood.as_wet_food(wrapped) == nil

      wet = %PetstoreClient.Models.WetFood{volume_ml: 400, food_type: "wet"}
      wrapped_wet = PetstoreClient.Models.PetFood.from_wet_food(wet)

      assert PetstoreClient.Models.PetFood.as_wet_food(wrapped_wet) == wet
      assert PetstoreClient.Models.PetFood.as_dry_food(wrapped_wet) == nil
    end

    test "a subtype payload without its discriminator decodes as the variant its mapping names" do
      result = PetstoreClient.ObjectSerializer.deserialize(~s({"volumeMl":400}), "WetFood")

      assert %PetstoreClient.Models.WetFood{} = result
      assert result.food_type == "wet"
    end

    test "a discriminator mapping entry that names a schema outside the union is ignored" do
      json = ~s({"foodType":"medication","drugName":"Amoxicillin"})

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
      end
    end

    test "a union whose discriminator maps no value matches its variants by shape" do
      json = ~s({"foodType":"dry","weightKg":2.5})

      assert %PetstoreClient.Models.DryFood{} =
               PetstoreClient.ObjectSerializer.deserialize(json, "TitledDiscriminatedMembers")
    end

    test "a union wrapper built from a variant holds that exact value and cannot replace it" do
      dry = %PetstoreClient.Models.DryFood{weight_kg: 2.5, food_type: "dry"}

      assert PetstoreClient.Models.PetFood.from_dry_food(dry) === dry
    end

    # A union value is the variant itself, so a null union is nil and there is no wrapper to build from it.
    test "building a union wrapper from a value never validates it or throws even for null" do
      food =
        PetstoreClient.Models.PetFood.from_dry_food(%PetstoreClient.Models.DryFood{
          food_type: "dry",
          weight_kg: -1
        })

      assert PetstoreClient.Models.PetFood.dry_food?(food)
      assert PetstoreClient.Models.PetFood.as_dry_food(food).weight_kg == -1

      for held <- [nil, "not a food"] do
        assert PetstoreClient.Models.PetFood.as_dry_food(held) == nil
        assert PetstoreClient.Models.PetTreatment.actual_instance(held) == held
      end
    end

    # A union value is the variant itself, so the match is a `case` on its struct (D1103).
    test "match calls the function of the variant the union holds and returns its result" do
      describe_food = fn food ->
        case food do
          %PetstoreClient.Models.DryFood{weight_kg: weight} -> "dry #{weight}"
          %PetstoreClient.Models.WetFood{} -> "wet"
        end
      end

      assert describe_food.(
               PetstoreClient.ObjectSerializer.deserialize(
                 ~s({"foodType":"dry","weightKg":2.5}),
                 "PetFood"
               )
             ) == "dry 2.5"

      assert describe_food.(
               PetstoreClient.ObjectSerializer.deserialize(
                 ~s({"foodType":"wet","volumeMl":400}),
                 "PetFood"
               )
             ) == "wet"

      slot =
        case PetstoreClient.ObjectSerializer.deserialize(~s({"text":"a"}), "SlotChoice") do
          %PetstoreClient.Models.TextChoice{text: text} -> "text #{text}"
          %PetstoreClient.Models.NumberChoice{} -> "number"
        end

      assert slot == "text a"
    end

    # The match is a `case` of the language, so the error is raised by the clause of the decoded variant.
    test "an error thrown by a match handler reaches the caller of match" do
      food =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"foodType":"dry","weightKg":2.5}),
          "PetFood"
        )

      assert_raise RuntimeError, "handler failed for 2.5", fn ->
        case food do
          %PetstoreClient.Models.DryFood{weight_kg: weight} ->
            raise "handler failed for #{weight}"

          %PetstoreClient.Models.WetFood{} ->
            "wet"
        end
      end
    end

    # A scalar variant is the plain value, so two of one type are told apart only by their place in the union.
    test "two union variants of the same type each have their own factory and accessor" do
      assert PetstoreClient.Models.IdOrCode.openapi_one_of() == [:"String.t()", :"String.t()"]
      assert PetstoreClient.Models.IdOrCode.build("a1") == "a1"

      seconds = PetstoreClient.Models.DossierSeconds.build(45.0)
      assert PetstoreClient.Models.DossierSeconds.matched_instances(seconds) == [45.0, 45.0]
      assert PetstoreClient.Models.DossierSeconds.actual_instance(seconds) == 45.0
    end

    test "a union body that cannot be decoded raises the serialization error such as a bad discriminator" do
      # A non-string discriminator, a discriminator key that differs in case
      # (so it is missing), and a null discriminator each fail to decode.
      for json <- [
            ~s({"foodType":7,"weightKg":2.5}),
            ~s({"FoodType":"dry","weightKg":2.5}),
            ~s({"foodType":null,"weightKg":2.5})
          ] do
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
        end
      end
    end

    test "a union wrapper built with no variant answers false for every variant check" do
      refute PetstoreClient.Models.PetFood.dry_food?(nil)
      refute PetstoreClient.Models.PetFood.wet_food?(nil)
      assert PetstoreClient.Models.PetFood.as_dry_food(nil) == nil
      assert PetstoreClient.Models.PetFood.as_wet_food(nil) == nil
    end

    test "a discriminator value set on a subtype is written as given not replaced by the default" do
      food = %PetstoreClient.Models.DryFood{weight_kg: 2.5, food_type: "custom"}

      assert Jason.decode!(PetstoreClient.ObjectSerializer.serialize(food))["foodType"] ==
               "custom"
    end
  end

  # -- anyOf without discriminator: PetTreatment --

  describe "anyOf PetTreatment" do
    test "a union given a value outside its variants is refused" do
      medication = %PetstoreClient.Models.Medication{drug_name: "Amoxicillin"}

      for value <- [["kibble"], [medication, "kibble"]] do
        assert_raise ArgumentError, fn ->
          PetstoreClient.Models.PetTreatment.from_medication(value)
        end

        assert_raise ArgumentError, fn ->
          PetstoreClient.Models.PetTreatment.from_surgery(value)
        end
      end
    end

    test "strings in a merged anyOf variant are written verbatim without HTML escaping" do
      medication = %PetstoreClient.Models.Medication{drug_name: "a<b>&c"}
      assert PetstoreClient.ObjectSerializer.serialize(medication) == ~s({"drugName":"a<b>&c"})
    end

    test "an anyOf value with a medication payload decodes to its medication variant" do
      json = ~s({"drugName":"Amoxicillin","dosage":"500mg"})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")

      assert %PetstoreClient.Models.Medication{} = result
      assert result.drug_name == "Amoxicillin"
    end

    test "an anyOf value with a surgery payload decodes to its surgery variant" do
      json = ~s({"procedureName":"Spay","durationMinutes":45})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")

      assert %PetstoreClient.Models.Surgery{} = result
    end

    test "a factory wraps its variant and only its is accessor answers true" do
      medication = %PetstoreClient.Models.Medication{drug_name: "Amoxicillin", dosage: "500mg"}

      wrapped = PetstoreClient.Models.PetTreatment.from_medication(medication)

      assert wrapped == medication
      assert PetstoreClient.Models.PetTreatment.medication?(wrapped)
      refute PetstoreClient.Models.PetTreatment.surgery?(wrapped)
      assert PetstoreClient.Models.PetTreatment.as_medication(wrapped) == medication
    end

    test "any Of wrappers have value equality and a matching hash" do
      json =
        ~s({"drugName":"Amoxicillin","dosage":"250mg","procedureName":"Spay","durationMinutes":45})

      first = PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")
      second = PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")

      other =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"drugName":"Doxycycline","dosage":"100mg"}),
          "PetTreatment"
        )

      assert first == second
      assert :erlang.phash2(first) == :erlang.phash2(second)
      refute first == other
    end

    test "a single variant any Of is its own actual and matched instance" do
      json = ~s({"drugName":"Amoxicillin","dosage":"500mg"})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")

      assert PetstoreClient.Models.PetTreatment.matched_instances(result) == [result]
      assert PetstoreClient.Models.PetTreatment.actual_instance(result) == result
    end

    test "an anyOf value survives a serialize and deserialize round trip" do
      json = ~s({"drugName":"Amoxicillin","dosage":"500mg"})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")
      serialized = PetstoreClient.ObjectSerializer.serialize(result)

      assert byte_size(serialized) > 0
    end

    test "an any Of keeps all matching variants medication and surgery losslessly" do
      # PetTreatment is documented as matching a medication, a surgery, OR
      # BOTH. A payload satisfying both variants at once must retain the
      # data of BOTH — not silently drop the second variant's fields on the
      # first match. The decoded value is an AnyOfComposite holding each
      # matched variant struct, and re-serializing it must emit the union of
      # all four fields so the co-satisfied payload round-trips losslessly.
      json =
        ~s({"drugName":"Amoxicillin","dosage":"250mg","procedureName":"Spay","durationMinutes":45})

      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")

      # Both variant structs are retained on the composite.
      assert %PetstoreClient.AnyOfComposite{instances: instances} = result

      assert [%PetstoreClient.Models.Medication{}, %PetstoreClient.Models.Surgery{}] =
               PetstoreClient.Models.PetTreatment.matched_instances(result)

      assert %PetstoreClient.Models.Medication{} =
               PetstoreClient.Models.PetTreatment.actual_instance(result)

      medication =
        Enum.find(instances, &match?(%PetstoreClient.Models.Medication{}, &1))

      surgery =
        Enum.find(instances, &match?(%PetstoreClient.Models.Surgery{}, &1))

      refute is_nil(medication)
      refute is_nil(surgery)

      # Medication data accessible.
      assert medication.drug_name == "Amoxicillin"
      assert medication.dosage == "250mg"

      # Surgery data accessible.
      assert surgery.procedure_name == "Spay"
      assert surgery.duration_minutes == 45

      # Every matched variant's field is also flattened onto the composite.
      assert PetstoreClient.AnyOfComposite.get(result, :drug_name) == "Amoxicillin"
      assert PetstoreClient.AnyOfComposite.get(result, :dosage) == "250mg"
      assert PetstoreClient.AnyOfComposite.get(result, :procedure_name) == "Spay"
      assert PetstoreClient.AnyOfComposite.get(result, :duration_minutes) == 45

      # Re-serialize: ALL FOUR fields survive the round-trip; nothing dropped.
      serialized = PetstoreClient.ObjectSerializer.serialize(result)
      assert serialized =~ "drugName"
      assert serialized =~ "Amoxicillin"
      assert serialized =~ "dosage"
      assert serialized =~ "250mg"
      assert serialized =~ "procedureName"
      assert serialized =~ "Spay"
      assert serialized =~ "durationMinutes"
      assert serialized =~ "45"

      # The merged object keeps the order of the variants and of their properties.
      assert serialized == json
    end

    # A struct cannot override `==`, so models are compared with `ObjectSerializer.equal?/2`.
    test "an anyOf value that holds two matching variants equals one built from a single variant with the same json" do
      surgery = %PetstoreClient.Models.Surgery{procedure_name: "P", notes: "n"}
      twice = %PetstoreClient.AnyOfComposite{instances: [surgery, surgery]}
      once = PetstoreClient.Models.PetTreatment.from_surgery(surgery)

      other =
        PetstoreClient.Models.PetTreatment.from_surgery(%PetstoreClient.Models.Surgery{
          procedure_name: "Q",
          notes: "n"
        })

      assert PetstoreClient.ObjectSerializer.serialize(twice) ==
               PetstoreClient.ObjectSerializer.serialize(once)

      assert PetstoreClient.ObjectSerializer.equal?(twice, once)
      assert PetstoreClient.ObjectSerializer.equal?(once, twice)
      refute PetstoreClient.ObjectSerializer.equal?(twice, other)
    end

    test "a union with no instance is refused when serialized with an error naming it" do
      error =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.serialize(%PetstoreClient.AnyOfComposite{})
        end

      assert error.message == "An anyOf value that holds no variant cannot be serialized"
    end

    test "any Of shared property collision keeps the last variant emitted once" do
      # anyOf-collision-last-wins: both Medication and Surgery declare `notes`.
      # When a PetTreatment retains both members with DIFFERENT `notes` values,
      # the merged encoding keeps the LAST-declared member's value (Surgery) and
      # emits `notes` exactly once — never a duplicate JSON key.
      composite = %PetstoreClient.AnyOfComposite{
        instances: [
          %PetstoreClient.Models.Medication{drug_name: "Amoxicillin", notes: "from-medication"},
          %PetstoreClient.Models.Surgery{procedure_name: "Spay", notes: "from-surgery"}
        ]
      }

      serialized = PetstoreClient.ObjectSerializer.serialize(composite)

      # Surgery is the later-declared member, so its `notes` wins the collision.
      assert serialized =~ "from-surgery"
      refute serialized =~ "from-medication"
      # `notes` appears exactly once — no duplicate key.
      assert length(String.split(serialized, ~s("notes"))) == 2
    end

    test "an anyOf keeps every variant that decodes even when no key matches" do
      candidates = [
        fn data -> PetstoreClient.ObjectSerializer.convert_to_type(data, "Category") end,
        fn data -> PetstoreClient.ObjectSerializer.convert_to_type(data, "Tag") end
      ]

      assert {:ok, %PetstoreClient.AnyOfComposite{instances: instances}} =
               PetstoreClient.ObjectSerializer.match_any_of(%{"unrelated" => 1}, candidates)

      assert [%PetstoreClient.Models.Category{}, %PetstoreClient.Models.Tag{}] = instances
    end

    test "a union of variants with only numeric additional properties serializes as a JSON object" do
      composite = %PetstoreClient.AnyOfComposite{
        instances: [
          %PetstoreClient.Models.Metadata{additional_properties: %{"0" => "x"}},
          %PetstoreClient.Models.Metadata{additional_properties: %{"1" => "y"}}
        ]
      }

      assert PetstoreClient.ObjectSerializer.serialize(composite) == ~s({"0":"x","1":"y"})
    end

    test "an anyOf keeps its variants in declaration order and not in alphabetical order" do
      assert PetstoreClient.Models.TreatmentRecord.openapi_any_of() == ["Surgery", "Medication"]
    end

    test "a shared property keeps the value of the later declared variant emitted once" do
      json = ~s({"drugName":"Amoxicillin","procedureName":"Spay","notes":"shared"})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "TreatmentRecord")

      assert %PetstoreClient.AnyOfComposite{instances: decoded} = result
      assert length(decoded) == 2

      # Declaration order is Surgery, then Medication: the later one's notes win.
      treatment = %PetstoreClient.AnyOfComposite{
        instances: [
          %PetstoreClient.Models.Surgery{procedure_name: "Spay", notes: "from-surgery"},
          %PetstoreClient.Models.Medication{drug_name: "Amoxicillin", notes: "from-medication"}
        ]
      }

      serialized = PetstoreClient.ObjectSerializer.serialize(treatment)

      assert serialized =~ "from-medication"
      refute serialized =~ "from-surgery"
      assert length(String.split(serialized, ~s("notes"))) == 2
    end

    test "a oneof with no discriminator decodes as the first declared variant that can read the payload" do
      for {json, text} <- [
            {~s({"number":3}), nil},
            {~s({"text":"a","later":1}), "a"},
            {~s({"other":1}), nil}
          ] do
        choice = PetstoreClient.ObjectSerializer.deserialize(json, "SlotChoice")
        assert PetstoreClient.Models.SlotChoice.text_choice?(choice)
        assert choice.text == text
      end
    end

    test "a union without a byte variant refuses base64 text and an empty array" do
      for json <- [~s("YWJj"), "[]"], union <- ["SlotChoice", "PetTreatment"] do
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(json, union)
        end
      end
    end

    test "decoding a union value that matches none of its candidates raises a serialization error" do
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(~s({"unexpected":"shape"}), "PetTreatment")
      end

      json = ~s({"unrelatedKey":"value","anotherUnknown":123})

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")
      end
    end

    test "an anyOf payload that matches no variant is refused" do
      # oneof-nondiscriminator-no-match-silent: a body matching neither
      # Medication nor Surgery must raise rather than return a silently-empty
      # union. resolve_any_of raises SerializationException on union no-match.
      json = ~s({"unrelatedKey":"value","anotherUnknown":123})

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(json, "PetTreatment")
      end

      candidates = [fn _ -> raise "no match" end]

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.resolve_any_of(%{}, candidates)
      end

      assert PetstoreClient.ObjectSerializer.match_any_of(%{}, candidates) == :no_match
    end

    test "an anyOf value decoded from data that matches two variants equals the value a factory builds from it" do
      decoded = PetstoreClient.ObjectSerializer.deserialize("45", "DossierSeconds")
      built = PetstoreClient.Models.DossierSeconds.build(45)

      assert length(PetstoreClient.Models.DossierSeconds.matched_instances(decoded)) == 2
      assert decoded == built
      assert :erlang.phash2(decoded) == :erlang.phash2(built)
    end

    test "a payload breaking a variant schema is refused as that variant" do
      for json <- [
            ~s({"foodType":3,"weightKg":2.5}),
            ~s({"FoodType":"dry","weightKg":2.5}),
            ~s({"foodType":"fish","weightKg":2.5}),
            ~s({"foodType":"dry"}),
            ~s({"foodType":"dry","weightKg":"heavy"})
          ] do
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(json, "PetFood")
        end
      end
    end

    test "unions with equal content compare and hash equally and unequal content compares unequal" do
      medication = %PetstoreClient.Models.Medication{drug_name: "Amoxicillin", dosage: "500mg"}
      first = PetstoreClient.Models.PetTreatment.from_medication(medication)

      second =
        PetstoreClient.Models.PetTreatment.from_medication(%PetstoreClient.Models.Medication{
          drug_name: "Amoxicillin",
          dosage: "500mg"
        })

      other =
        PetstoreClient.Models.PetTreatment.from_medication(%PetstoreClient.Models.Medication{
          drug_name: "Ibuprofen",
          dosage: "200mg"
        })

      assert first == second
      assert :erlang.phash2(first) == :erlang.phash2(second)
      assert first != other
    end

    defmodule RefusingApiClient do
      @moduledoc false

      def send_request(_method, _url, _headers, _body) do
        send(self(), :request_sent)
        %PetstoreClient.ApiHttpResponse{status_code: 200, body: "", headers: %{}}
      end
    end

    # The first of the sample values that a union decodes, or that it refuses.
    defp union_sample(union, decodes?) do
      Enum.find([true, 12, "text"], fn value ->
        try do
          union.build(value)
          decodes?
        rescue
          PetstoreClient.Errors.SerializationException -> not decodes?
        end
      end)
    end

    test "writing a union that holds none of its variants is refused naming the union" do
      assert_raise PetstoreClient.Errors.SerializationException,
                   ~r/SetPetAvatarThumbnailRequest/,
                   fn ->
                     PetstoreClient.Models.SetPetAvatarThumbnailRequest.build(42)
                   end

      {:ok, modules} = :application.get_key(Application.get_application(PetstoreClient), :modules)

      unions =
        Enum.filter(modules, &(Code.ensure_loaded?(&1) and function_exported?(&1, :build, 1)))

      state = %{
        config: PetstoreClient.Configuration.new(base_url: "http://union.invalid"),
        api_client: RefusingApiClient
      }

      for union <- unions,
          any_of = function_exported?(union, :openapi_any_of, 0),
          any_of or function_exported?(union, :openapi_one_of, 0),
          not function_exported?(union, :openapi_discriminator_name, 0),
          wrong = union_sample(union, false) do
        valid = union_sample(union, true)

        mixed =
          if any_of and valid,
            do: [%PetstoreClient.AnyOfComposite{instances: [valid, wrong]}],
            else: []

        text =
          "#{union |> Module.split() |> List.last()} holds a value that is not one of its variants"

        for value <- [wrong | mixed] do
          write = fn -> PetstoreClient.ObjectSerializer.prepare_body(value, union) end

          error =
            assert_raise PetstoreClient.Errors.SerializationException, fn ->
              PetstoreClient.ObjectSerializer.serialize(write.())
            end

          assert error.message =~ text

          assert_raise PetstoreClient.Errors.SerializationException, fn ->
            PetstoreClient.Api.BaseApi.invoke_api(
              state,
              :post,
              "/items",
              %{},
              %{},
              write.(),
              [],
              "application/json",
              nil
            )
          end
        end
      end

      refute_received :request_sent

      # A list item whose declared type is a union is checked too.
      assert_raise PetstoreClient.Errors.SerializationException,
                   ~r/PetFood holds a value that is not one of its variants/,
                   fn ->
                     PetstoreClient.ObjectSerializer.sanitize_field([12], "[PetFood]")
                   end
    end

    test "a binary value or a list of binary values is written as a list of base64 text items" do
      payloads = [<<0x01, 0x02, 0x03, 0x04>>, <<0x05, 0x06, 0x07, 0x08>>]

      assert PetstoreClient.Models.SetPetAvatarThumbnailRequest.serialize(payloads) == [
               "AQIDBA==",
               "BQYHCA=="
             ]
    end
  end

  # -- oneOf of byte variants: SetPetAvatarThumbnailRequest --

  # SetPetAvatarThumbnailRequest is a non-discriminated `oneOf` of
  #   [ a scalar `format: byte` value, an array of `format: byte` values ].
  # `format: byte` travels on the wire as a base64 STRING. The Elixir union
  # holds the native byte form (a bare `binary()`, or a list of them); the
  # `format: byte` marker must survive INSIDE the union so each byte variant
  # round-trips through base64 — the exact path the bare scalar `format: byte`
  # field already uses. Guards against: a scalar byte value emitted raw/
  # unencoded (Elixir `binary()` is indistinguishable from a plain string at
  # the generic serializer), and a scalar base64 string mis-parsed element-by-
  # element into a list because the codegen lists the array variant first.
  describe "setPetAvatarThumbnail byte oneOf round-trips through base64" do
    test "treatment Record tries variants in declaration order" do
      assert SetPetAvatarThumbnailRequest.openapi_one_of() == [:"binary()", :"[binary()]"]
    end

    test "a one Of with a byte string variant round trips through base64 and a non list is refused" do
      raw = <<0x01, 0x02, 0x03, 0x04>>

      assert SetPetAvatarThumbnailRequest.build(SetPetAvatarThumbnailRequest.serialize(raw)) ==
               raw

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        SetPetAvatarThumbnailRequest.build(42)
      end
    end

    test "a byte variant of a oneOf round trips through base64 text" do
      # A scalar base64 string must resolve to the SCALAR variant (one
      # `binary()`), NOT be mis-parsed element-by-element into a list. The
      # array variant "[binary()]" is listed first, so this also pins the
      # ordering fix.
      raw = <<0x01, 0x02, 0x03, 0x04>>

      restored = SetPetAvatarThumbnailRequest.build("AQIDBA==")

      assert is_binary(restored)
      refute is_list(restored)
      assert restored == raw
      assert byte_size(restored) == 4
    end

    test "a union wrapper built from its second variant holds that exact value" do
      assert SetPetAvatarThumbnailRequest.build([Base.encode64("a"), Base.encode64("b")]) == [
               "a",
               "b"
             ]
    end

    test "an array of byte variant of a oneOf round trips through base64 text" do
      first = <<0x01, 0x02, 0x03, 0x04>>
      second = <<0x05, 0x06>>

      wire = SetPetAvatarThumbnailRequest.serialize([first, second])

      # An array of base64 STRINGS — NOT an array of int-arrays nor raw bytes.
      assert wire == ["AQIDBA==", "BQY="]
      assert Enum.all?(wire, &is_binary/1)

      restored = SetPetAvatarThumbnailRequest.build(wire)

      assert restored == [first, second]
    end

    test "a one Of without a discriminator decodes each JSON shape to the variant that describes it" do
      raw = <<0x01, 0x02, 0x03, 0x04>>

      scalar = SetPetAvatarThumbnailRequest.build("AQIDBA==")
      array = SetPetAvatarThumbnailRequest.build(["AQIDBA=="])

      assert scalar == raw
      refute is_list(scalar)
      assert array == [raw]
    end
  end

  # -- allOf: PetWithOwner --

  describe "allOf PetWithOwner" do
    test "an all Of composite deserializes all of its properties" do
      json =
        ~s({"name":"doggie","photoUrls":["http://example.com/photo.jpg"],"ownerName":"John","ownerEmail":"john@example.com"})

      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetWithOwner")

      assert %PetstoreClient.Models.PetWithOwner{} = result
      assert result.name == "doggie"
      assert result.owner_name == "John"
      assert result.owner_email == "john@example.com"
    end

    test "a PetWithOwner serializes to JSON" do
      json =
        ~s({"name":"Fido","photoUrls":["http://example.com/fido.jpg"],"ownerName":"John Doe"})

      result = PetstoreClient.ObjectSerializer.deserialize(json, "PetWithOwner")
      serialized = PetstoreClient.ObjectSerializer.serialize(result)

      assert serialized =~ "Fido"
      assert serialized =~ "John Doe"
    end

    test "an allOf PetWithOwner round trip preserves all fields" do
      json =
        ~s({"name":"Buddy","photoUrls":["http://example.com/buddy.jpg"],"ownerName":"Jane Smith"})

      original = PetstoreClient.ObjectSerializer.deserialize(json, "PetWithOwner")
      serialized = PetstoreClient.ObjectSerializer.serialize(original)
      restored = PetstoreClient.ObjectSerializer.deserialize(serialized, "PetWithOwner")

      assert restored.name == original.name
      assert restored.owner_name == original.owner_name
    end
  end

  # -- allOf with a discriminator: Vehicle (explicit mapping) and Shape (schema name) --

  describe "allOf with a discriminator Vehicle and Shape" do
    test "an all Of base decodes to the subtype its explicit discriminator mapping names" do
      json = ~s({"vehicleType":"car","plate":"AB-12","doorCount":4})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "Vehicle")

      assert %PetstoreClient.Models.Car{} = result
      assert result.plate == "AB-12"
      assert result.door_count == 4

      truck =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"vehicleType":"truck","plate":"T-1"}),
          "Vehicle"
        )

      assert %PetstoreClient.Models.Truck{} = truck
    end

    test "an all Of base decodes to the subtype its implicit schema name mapping names" do
      json = ~s({"shapeType":"Circle","radius":1.5})
      result = PetstoreClient.ObjectSerializer.deserialize(json, "Shape")

      assert %PetstoreClient.Models.Circle{} = result
      assert result.radius == 1.5
    end

    test "an unknown all Of discriminator value fails and the error names the value" do
      json = ~s({"vehicleType":"boat","plate":"B-1"})

      err =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(json, "Vehicle")
        end

      assert err.message =~ "boat"
    end

    test "an all Of base payload without its discriminator fails" do
      json = ~s({"plate":"AB-12"})

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(json, "Vehicle")
      end
    end

    test "an all Of subtype writes its discriminator value when serialized" do
      json = ~s({"plate":"AB-12","doorCount":4})
      car = PetstoreClient.ObjectSerializer.deserialize(json, "Car")
      serialized = PetstoreClient.ObjectSerializer.serialize(car)

      assert serialized =~ ~s("vehicleType":"car")
    end

    test "an all Of subtype of a base with an optional discriminator writes its mapping value" do
      json = ~s({"registration":"R-1"})
      boat = PetstoreClient.ObjectSerializer.deserialize(json, "Boat")
      serialized = PetstoreClient.ObjectSerializer.serialize(boat)

      assert serialized =~ ~s("vesselType":"boat")
    end
  end

  test "an anyOf value is written with its variants and their properties in declaration order" do
    composite = %PetstoreClient.AnyOfComposite{
      instances: [
        %PetstoreClient.Models.Medication{
          drug_name: "Amoxicillin",
          dosage: "5mg",
          notes: "first"
        },
        %PetstoreClient.Models.Surgery{
          procedure_name: "Spay",
          duration_minutes: 45,
          notes: "second"
        }
      ]
    }

    assert PetstoreClient.ObjectSerializer.serialize(composite) ==
             ~s({"drugName":"Amoxicillin","dosage":"5mg","notes":"second","procedureName":"Spay","durationMinutes":45})
  end

  test "the accessor of a value type variant not held is empty rather than zero" do
    text = PetstoreClient.Models.ReadingLevel.build("high")
    number = PetstoreClient.Models.ReadingLevel.build(0)

    assert PetstoreClient.Models.ReadingLevel.actual_instance(text) == "high"
    assert PetstoreClient.Models.ReadingLevel.matched_instances(text) == ["high"]
    assert PetstoreClient.Models.ReadingLevel.matched_instances(number) == [0]
    assert PetstoreClient.Models.ReadingLevel.matched_instances(nil) == []
  end

  test "a union prints the value it holds" do
    medication = %PetstoreClient.Models.Medication{drug_name: "Ibuprofen-7", dosage: "2mg"}
    union = PetstoreClient.Models.PetTreatment.from_medication(medication)

    assert inspect(union) == inspect(medication)
    assert inspect(union) =~ "Ibuprofen-7"
    refute inspect(union) =~ "PetTreatment"
  end
end

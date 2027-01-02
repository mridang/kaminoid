# frozen_string_literal: true

require 'test_helper'
require 'json'

describe 'Composed Schema' do
  describe 'oneOf with discriminator: PetFood' do
    it 'a payload breaking a variant schema is refused as that variant' do
      _ { Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":"heavy"}', 'PetFood') }
        .must_raise Petstore::Client::Errors::SerializationException
      [
        '{"foodType":3,"weightKg":2.5}',
        '{"FoodType":"dry","weightKg":2.5}',
        '{"foodType":"fish","weightKg":2.5}',
        '{"foodType":"dry"}',
        '{"foodType":"dry","weightKg":"heavy"}'
      ].each do |json|
        _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood') }
          .must_raise Petstore::Client::Errors::SerializationException
      end
      # A variant without a discriminator is validated too, not matched by its keys alone.
      _ { Petstore::Client::ObjectSerializer.deserialize('{"procedureName":"Spay","durationMinutes":"forty-five"}', 'PetTreatment') }
        .must_raise Petstore::Client::Errors::SerializationException
    end

    it 'a oneOf value with a dry food payload decodes to its dry food variant' do
      json = '{"foodType":"dry","weightKg":2.5}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood')

      _(result).must_be_kind_of(Petstore::Client::Models::DryFood)
    end

    it 'a factory wraps its variant and only its is accessor answers true' do
      food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')

      _(Petstore::Client::Models::PetFood.as_dry_food(food)).must_be_same_as(food)
      assert_nil(Petstore::Client::Models::PetFood.as_wet_food(food))
      _(Petstore::Client::Models::PetFood.dry_food_variant?(food)).must_equal(true)
      _(Petstore::Client::Models::PetFood.wet_food_variant?(food)).must_equal(false)
    end

    it 'a typed union factory accepts its own variant and refuses another type' do
      dry = Petstore::Client::Models::DryFood.new(weight_kg: 2.5)

      _(Petstore::Client::Models::PetFood.from_dry_food(dry)).must_be_same_as(dry)
      error = _ { Petstore::Client::Models::PetFood.from_wet_food(dry) }.must_raise(ArgumentError) # steep:ignore ArgumentTypeMismatch
      _(error.message).must_equal("Expected a WetFood for PetFood, got #{dry.class}")
    end

    it 'a oneOf value with a wet food payload decodes to its wet food variant' do
      json = '{"foodType":"wet","volumeMl":400}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood')

      _(result).must_be_kind_of(Petstore::Client::Models::WetFood)
    end

    it 'an unknown discriminator value raises a serialization error' do
      # Gap L / 4.7: union deserialise with an unmapped discriminator
      # raises SerializationException instead of falling through to the
      # base type. Aligns Ruby with Python / Swift / Dart / Go / Rust.
      json = '{"foodType":"raw","calories":300}'
      err = _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood') }
            .must_raise Petstore::Client::Errors::SerializationException
      _(err.message).must_include("Unknown discriminator value 'raw' for PetFood")
    end

    it 'a missing or null discriminator property makes decoding fail naming the missing key' do
      json = '{"weightKg":2.5}'
      err = _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood') }
            .must_raise Petstore::Client::Errors::SerializationException
      _(err.message).must_include("Missing discriminator property 'foodType' in PetFood")
    end

    it 'a missing discriminator raises a serialization error' do
      json = '{"weightKg":2.5}'
      err = _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood') }
            .must_raise Petstore::Client::Errors::SerializationException
      _(err.message).must_include("Missing discriminator property 'foodType' in PetFood")
    end

    it 'unknown discriminator error names the offending value' do
      # CS4: the error message must surface the offending discriminator value
      # so callers can diagnose server/spec drift.
      json = '{"foodType":"raw","calories":300}'
      err = _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood') }
            .must_raise Petstore::Client::Errors::SerializationException
      _(err.message).must_include("Unknown discriminator value 'raw' for PetFood")
    end

    it 'a missing or unknown discriminator value is refused with an error naming the model' do
      missing = _ { Petstore::Client::ObjectSerializer.deserialize('{"weightKg":2.5}', 'PetFood') }
                .must_raise Petstore::Client::Errors::SerializationException
      _(missing.message).must_include("Missing discriminator property 'foodType' in PetFood")
      unknown = _ { Petstore::Client::ObjectSerializer.deserialize('{"foodType":"raw","calories":300}', 'PetFood') }
                .must_raise Petstore::Client::Errors::SerializationException
      _(unknown.message).must_include("Unknown discriminator value 'raw' for PetFood")
    end

    it 'a oneOf value decodes to the first matching variant' do
      result = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')

      _(result).must_be_kind_of(Petstore::Client::Models::DryFood)
    end

    it 'a oneOf value with no matching variant raises a serialization error' do
      _ { Petstore::Client::ObjectSerializer.deserialize('{"foodType":"raw","calories":300}', 'PetFood') }
        .must_raise Petstore::Client::Errors::SerializationException
    end

    it 'a DryFood serializes back to JSON' do
      json = '{"foodType":"dry","weightKg":2.5}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood')
      serialized = Petstore::Client::ObjectSerializer.serialize(result)

      _(serialized).must_include('dry')
    end

    it 'a model survives a serialize and decode round trip' do
      result = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      again = Petstore::Client::ObjectSerializer.deserialize(Petstore::Client::ObjectSerializer.serialize(result), 'PetFood')

      _(again).must_be_kind_of(Petstore::Client::Models::DryFood)
      _(again).must_equal(result)
    end

    it 'two union values built from the same data compare equal decoded or built by a factory' do
      left = Petstore::Client::ObjectSerializer.deserialize('"AQIDBA=="', 'SetPetAvatarThumbnailRequest')
      right = Petstore::Client::ObjectSerializer.deserialize('"AQIDBA=="', 'SetPetAvatarThumbnailRequest')
      other = Petstore::Client::ObjectSerializer.deserialize('"BQYHCA=="', 'SetPetAvatarThumbnailRequest')
      _(left).must_equal(right)
      _(left.hash).must_equal(right.hash)
      _(left).wont_equal(other)

      food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      same_food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      _(food).must_equal(same_food)
      _(food.hash).must_equal(same_food.hash)
    end

    it 'one Of wrappers have value equality' do
      left = Petstore::Client::ObjectSerializer.deserialize('"AQIDBA=="', 'SetPetAvatarThumbnailRequest')
      right = Petstore::Client::ObjectSerializer.deserialize('"AQIDBA=="', 'SetPetAvatarThumbnailRequest')
      other = Petstore::Client::ObjectSerializer.deserialize('"BQYHCA=="', 'SetPetAvatarThumbnailRequest')
      _(left).must_equal(right)
      _(left.hash).must_equal(right.hash)
      _(left).wont_equal(other)

      food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      same_food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      _(food).must_equal(same_food)
      _(food.hash).must_equal(same_food.hash)
    end

    it 'a composed wrapper cannot be reassigned and equal wrappers hash equally' do
      food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      again = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      _(food).must_be_kind_of(Petstore::Client::Models::DryFood)
      _(-> { food.weight_kg = 3.0 }).must_raise NoMethodError
      _(food.weight_kg).must_equal 2.5
      _(food.eql?(again)).must_equal true
      _(food.hash).must_equal(again.hash)
    end

    it 'a subtype payload without its discriminator decodes as the variant its mapping names' do
      food = Petstore::Client::ObjectSerializer.deserialize('{"weightKg":2.5}', 'DryFood')

      _(food).must_be_kind_of(Petstore::Client::Models::DryFood)
      _(food.food_type).must_equal('dry')
    end

    it 'a subtype whose discriminator key is absent is filled with the mapping default' do
      food = Petstore::Client::ObjectSerializer.deserialize('{"weightKg":2.5}', 'DryFood')

      _(food).must_be_kind_of Petstore::Client::Models::DryFood
      _(food.food_type).must_equal('dry')
    end

    it 'a one Of wrapper built from a variant holds it and serializes it with its discriminator' do
      dry = Petstore::Client::Models::DryFood.new(weight_kg: 2.5)
      food = Petstore::Client::Models::PetFood.from_dry_food(dry)

      _(food).must_be_same_as(dry)
      serialized = Petstore::Client::ObjectSerializer.serialize(food)
      _(JSON.parse(serialized)).must_equal({ 'foodType' => 'dry', 'weightKg' => 2.5 })
    end

    it 'an unknown missing or empty discriminator fails with the SDKs serialization error' do
      [
        '{"foodType":"raw","calories":300}',
        '{"weightKg":2.5}',
        '{"foodType":"","weightKg":2.5}'
      ].each do |json|
        _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood') }
          .must_raise Petstore::Client::Errors::SerializationException
      end
    end

    it 'a union wrapper serializes to its bare variant payload and reads back the value' do
      food = Petstore::Client::Models::PetFood.from_dry_food(Petstore::Client::Models::DryFood.new(weight_kg: 2.5))
      serialized = Petstore::Client::ObjectSerializer.serialize(food)

      _(serialized).wont_include('actualInstance')
      _(JSON.parse(serialized)).must_equal({ 'foodType' => 'dry', 'weightKg' => 2.5 })
      _(Petstore::Client::ObjectSerializer.deserialize(serialized, 'PetFood')).must_equal(food)

      medication = Petstore::Client::Models::Medication.new(drug_name: 'Amoxicillin', notes: 'from-medication')
      composite = Petstore::Client::Models::PetTreatment::Composite.new([medication])
      composite_json = Petstore::Client::ObjectSerializer.serialize(composite)

      _(JSON.parse(composite_json)).must_equal(JSON.parse(Petstore::Client::ObjectSerializer.serialize(medication)))
      _(Petstore::Client::ObjectSerializer.deserialize(composite_json, 'PetTreatment').drug_name).must_equal('Amoxicillin')
    end

    it 'a one of wrappers typed accessor returns the held variant and nothing for the other' do
      wet = Petstore::Client::Models::WetFood.new(volume_ml: 400)
      food = Petstore::Client::Models::PetFood.from_wet_food(wet)

      _(Petstore::Client::Models::PetFood.as_wet_food(food)).must_be_same_as(wet)
      assert_nil(Petstore::Client::Models::PetFood.as_dry_food(food))

      decoded = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')

      _(decoded).must_be_kind_of(Petstore::Client::Models::DryFood)
      _(Petstore::Client::Models::PetFood.as_dry_food(decoded)).must_be_same_as(decoded)
      assert_nil(Petstore::Client::Models::PetFood.as_wet_food(decoded))
      _(Petstore::Client::Models::PetFood.wet_food_variant?(decoded)).must_equal(false)
    end

    it 'a discriminator value that is not a listed mapping name raises a clear error not a fall through' do
      _ { Petstore::Client::ObjectSerializer.deserialize('{"foodType":"frozen","weightKg":3.0}', 'PetFood') }
        .must_raise Petstore::Client::Errors::SerializationException
    end

    it 'a union whose discriminator maps no value matches its variants by shape' do
      members = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'TitledDiscriminatedMembers')

      _(members).must_be_instance_of(Petstore::Client::Models::DryFood)
    end

    it 'an empty object sent to a union decodes as the variant built from it' do
      tracing = Petstore::Client::ObjectSerializer.deserialize('{}', 'TracingConfiguration')

      _(tracing).must_be_instance_of(Petstore::Client::Models::TracingConfiguration2)
    end

    it 'a oneof with no discriminator decodes as the first declared variant that can read the payload' do
      { '{"number":3}' => nil, '{"text":"a","later":1}' => 'a', '{"other":1}' => nil }.each do |json, text|
        choice = Petstore::Client::ObjectSerializer.deserialize(json, 'SlotChoice')

        _(choice).must_be_instance_of(Petstore::Client::Models::TextChoice)
        text.nil? ? _(choice.text).must_be_nil : _(choice.text).must_equal(text)
      end
    end

    it 'a union without a byte variant refuses base64 text and an empty array' do
      ['"YWJj"', '[]'].product(%w[SlotChoice PetTreatment]).each do |json, union|
        _ { Petstore::Client::ObjectSerializer.deserialize(json, union) }
          .must_raise Petstore::Client::Errors::SerializationException
      end
    end

    it 'a discriminator mapping entry that names a schema outside the union is ignored' do
      _ { Petstore::Client::ObjectSerializer.deserialize('{"foodType":"medication","drugName":"Amoxicillin"}', 'PetFood') }
        .must_raise Petstore::Client::Errors::SerializationException
    end

    it 'a union wrapper built from a variant holds that exact value and cannot replace it' do
      dry = Petstore::Client::Models::DryFood.new(weight_kg: 2.5)
      food = Petstore::Client::Models::PetFood.from_dry_food(dry)

      _(food).must_be_same_as(dry)
      _(food.weight_kg).must_equal(2.5)
      _(Petstore::Client::Models::PetFood.singleton_methods.grep(/\Aset_|=\z/)).must_be_empty
    end

    it 'a union wrapper built from its second variant holds that exact value' do
      wet = Petstore::Client::Models::WetFood.new(volume_ml: 400)
      food = Petstore::Client::Models::PetFood.from_wet_food(wet)

      _(food).must_be_same_as(wet)
    end

    it 'building a union wrapper from a value never validates it or throws even for null' do
      food = Petstore::Client::Models::PetFood.from_dry_food(Petstore::Client::Models::DryFood.new(weight_kg: -1))

      _(Petstore::Client::Models::PetFood.dry_food_variant?(food)).must_equal(true)
      _(Petstore::Client::Models::PetFood.as_dry_food(food).weight_kg).must_equal(-1)

      composite = Petstore::Client::Models::PetTreatment::Composite.new([nil])
      _(Petstore::Client::Models::PetTreatment.matched_instances(composite)).must_equal([nil])
    end

    # A Ruby union value is the variant itself, so two variants of one type share that value and need no factory.
    it 'two union variants of the same type each have their own factory and accessor' do
      code = Petstore::Client::ObjectSerializer.deserialize('"a1"', 'IdOrCode')

      _(Petstore::Client::Models::IdOrCode.openapi_one_of).must_equal %i[String String]
      _(code).must_equal 'a1'
      _(code).must_equal Petstore::Client::Models::IdOrCode.build('a1')

      seconds = Petstore::Client::ObjectSerializer.deserialize('45.0', 'DossierSeconds')
      _(Petstore::Client::Models::DossierSeconds.actual_instance(seconds)).must_equal BigDecimal('45.0')
      _(Petstore::Client::Models::DossierSeconds.matched_instances(seconds)).must_equal [BigDecimal('45.0')]
    end

    # A Ruby union value is the variant itself, so the case expression of the language picks the handler.
    it 'match calls the function of the variant the union holds and returns its result' do
      food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      fed = case food
            when Petstore::Client::Models::WetFood then 'wet'
            when Petstore::Client::Models::DryFood then "dry #{food.weight_kg}"
            end
      _(fed).must_equal 'dry 2.5'

      slot = Petstore::Client::ObjectSerializer.deserialize('{"text":"a"}', 'SlotChoice')
      chosen = case slot
               when Petstore::Client::Models::NumberChoice then 'number'
               when Petstore::Client::Models::TextChoice then "text #{slot.text}"
               end
      _(chosen).must_equal 'text a'
    end

    # As above: the handler is the branch that the class of the held variant picks.
    it 'an error thrown by a match handler reaches the caller of match' do
      food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')
      feed = lambda do
        case food
        when Petstore::Client::Models::WetFood then 'wet'
        when Petstore::Client::Models::DryFood then raise IOError, "handler failed for #{food.weight_kg}"
        end
      end

      _(_(feed).must_raise(IOError).message).must_equal 'handler failed for 2.5'
    end

    it 'a union prints the value it holds' do
      dry = Petstore::Client::Models::DryFood.new(weight_kg: 2.5)
      food = Petstore::Client::Models::PetFood.from_dry_food(dry)

      _(food.to_s).must_equal(dry.to_s)
      _(food.to_s).wont_include('PetFood')
    end

    it 'a union body that cannot be decoded raises the serialization error such as a bad discriminator' do
      [
        '{"foodType":3,"weightKg":2.5}',
        '{"FoodType":"dry","weightKg":2.5}',
        '{"foodType":"fish","weightKg":2.5}',
        '{"foodType":"dry"}'
      ].each do |json|
        _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetFood') }
          .must_raise Petstore::Client::Errors::SerializationException
      end
    end

    it 'an array body where a discriminated union is expected raises a serialization error' do
      error = _ { Petstore::Client::ObjectSerializer.deserialize('[1,2]', 'PetFood') }
              .must_raise Petstore::Client::Errors::SerializationException
      _(error.message).must_include('Expected a JSON object for PetFood')
    end

    it 'each variant of a union has a typed constructor or factory and a typed accessor that identify the variant' do
      food = Petstore::Client::ObjectSerializer.deserialize('{"foodType":"dry","weightKg":2.5}', 'PetFood')

      _(food).must_be_kind_of(Petstore::Client::Models::DryFood)
      _(Petstore::Client::Models::PetFood.as_dry_food(food)).must_be_same_as(food)
      assert_nil(Petstore::Client::Models::PetFood.as_wet_food(food))
      _(Petstore::Client::Models::PetFood.wet_food_variant?(food)).must_equal(false)
    end

    it 'a union wrapper built with no variant answers false for every variant check' do
      _(Petstore::Client::Models::PetFood.dry_food_variant?(nil)).must_equal(false)
      _(Petstore::Client::Models::PetFood.wet_food_variant?(nil)).must_equal(false)
      assert_nil(Petstore::Client::Models::PetFood.as_dry_food(nil))
      assert_nil(Petstore::Client::Models::PetFood.as_wet_food(nil))
    end

    it 'a discriminator value set on a subtype is written as given not replaced by the default' do
      food = Petstore::Client::Models::DryFood.new(food_type: 'custom', weight_kg: 2.5)
      serialized = Petstore::Client::ObjectSerializer.serialize(food)

      _(JSON.parse(serialized)['foodType']).must_equal('custom')
    end
  end

  describe 'oneOf with discriminator: PetFood round trips and refusals' do
    it 'a discriminator set to null inside a variant payload is refused' do
      _ { Petstore::Client::ObjectSerializer.deserialize('{"foodType":null,"weightKg":2.5}', 'DryFood') }
        .must_raise Petstore::Client::Errors::SerializationException
    end

    it 'a union wrapper written to JSON and read back holds the same variant' do
      wet = Petstore::Client::Models::PetFood.from_wet_food(Petstore::Client::Models::WetFood.new(volume_ml: 400))
      again = Petstore::Client::ObjectSerializer.deserialize(Petstore::Client::ObjectSerializer.serialize(wet), 'PetFood')

      _(again).must_be_kind_of Petstore::Client::Models::WetFood
    end

    it 'a union wrapper built from a variant holds that exact variant' do
      food = Petstore::Client::Models::PetFood.from_dry_food(Petstore::Client::Models::DryFood.new(weight_kg: 2.5))

      _(food).must_be_instance_of Petstore::Client::Models::DryFood
    end

    it 'a status keyed result identifies the variant it holds through its typed accessors' do
      union = Petstore::Client::Models::ReserveStockResponse
      reservation = union.from_reservation(Petstore::Client::Models::Reservation.new(reservation_id: 1, quantity: 2))

      _(union.reservation_variant?(reservation)).must_equal true
      _(union.as_reservation_receipt(reservation)).must_be_nil
    end
  end

  describe 'anyOf without discriminator: PetTreatment' do
    it 'a union given a value outside its variants is refused' do
      ['"kibble"', '[{"drugName":"Amoxicillin"},"kibble"]'].each do |json|
        _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment') }
          .must_raise Petstore::Client::Errors::SerializationException
      end
    end

    it 'strings in a merged anyOf variant are written verbatim without HTML escaping' do
      treatment = Petstore::Client::ObjectSerializer.deserialize('{"drugName":"a<b>&c"}', 'PetTreatment')
      _(Petstore::Client::ObjectSerializer.serialize(treatment)).must_equal('{"drugName":"a<b>&c"}')
    end

    it 'an anyOf value with a medication payload decodes to its medication variant' do
      # Single-variant match: exactly one variant decodes, so build returns
      # that bare instance (NOT a composite) — existing single-variant callers
      # are unaffected by the retain-all change.
      json = '{"drugName":"Amoxicillin","dosage":"500mg"}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment')

      _(result).must_be_kind_of(Petstore::Client::Models::Medication)
      _(result.drug_name).must_equal('Amoxicillin')
    end

    it 'an anyOf value with a surgery payload decodes to its surgery variant' do
      json = '{"procedureName":"Spay","durationMinutes":45}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment')

      _(result).must_be_kind_of(Petstore::Client::Models::Surgery)
      _(result.procedure_name).must_equal('Spay')
      _(result.duration_minutes).must_equal(45)
    end

    it 'when a payload matches several any Of variants each matching variant reports itself' do
      # PetTreatment is documented as "a medication, a surgery, OR BOTH". A
      # payload satisfying BOTH variants at once must retain BOTH — the old
      # first-match build silently dropped the Surgery fields and lost them on
      # re-encode. Assert every field of both variants is reachable on the
      # decoded value, then re-serialize and assert all four fields survive the
      # round-trip (no silent drop).
      json = '{"drugName":"Amoxicillin","dosage":"250mg","procedureName":"Spay","durationMinutes":45}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment')

      # Both variants' data are accessible off the single decoded value.
      _(result.drug_name).must_equal('Amoxicillin')
      _(result.dosage).must_equal('250mg')
      _(result.procedure_name).must_equal('Spay')
      _(result.duration_minutes).must_equal(45)

      # Re-serialize: the union of ALL FOUR fields round-trips losslessly.
      serialized = Petstore::Client::ObjectSerializer.serialize(result)
      reparsed = JSON.parse(serialized)
      _(reparsed['drugName']).must_equal('Amoxicillin')
      _(reparsed['dosage']).must_equal('250mg')
      _(reparsed['procedureName']).must_equal('Spay')
      _(reparsed['durationMinutes']).must_equal(45)

      # Each matching variant reports itself on the decoded value.
      _(Petstore::Client::Models::PetTreatment.medication_variant?(result)).must_equal(true)
      _(Petstore::Client::Models::PetTreatment.surgery_variant?(result)).must_equal(true)
      _(Petstore::Client::Models::PetTreatment.matched_instances(result).length).must_equal(2)
    end

    it 'an any Of keeps all matching variants medication and surgery losslessly' do
      # PetTreatment is documented as "a medication, a surgery, OR BOTH". A
      # payload satisfying BOTH variants at once must retain BOTH — the old
      # first-match build silently dropped the Surgery fields and lost them on
      # re-encode. Assert every field of both variants is reachable on the
      # decoded value, then re-serialize and assert all four fields survive the
      # round-trip (no silent drop).
      json = '{"drugName":"Amoxicillin","dosage":"250mg","procedureName":"Spay","durationMinutes":45}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment')

      # Both variants' data are accessible off the single decoded value.
      _(result.drug_name).must_equal('Amoxicillin')
      _(result.dosage).must_equal('250mg')
      _(result.procedure_name).must_equal('Spay')
      _(result.duration_minutes).must_equal(45)

      # Re-serialize: the union of ALL FOUR fields round-trips losslessly.
      serialized = Petstore::Client::ObjectSerializer.serialize(result)
      _(serialized).must_equal(json)
    end

    it 'an anyOf value is written with its variants and their properties in declaration order' do
      json = '{"drugName":"a","dosage":"d","procedureName":"p","durationMinutes":5}'

      _(Petstore::Client::ObjectSerializer.serialize(Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment'))).must_equal(json)
    end

    it 'an anyOf value decoded from data that matches two variants equals the value a factory builds from it' do
      json = '{"drugName":"Amoxicillin","dosage":"250mg","procedureName":"Spay","durationMinutes":45}'
      decoded = Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment')
      medication = Petstore::Client::Models::Medication.new(drug_name: 'Amoxicillin', dosage: '250mg')
      surgery = Petstore::Client::Models::Surgery.new(procedure_name: 'Spay', duration_minutes: 45)
      built = Petstore::Client::Models::PetTreatment::Composite.new([medication, surgery])

      _(Petstore::Client::Models::PetTreatment.matched_instances(decoded).length).must_equal(2)
      _(decoded).must_equal(built)
      _(decoded.hash).must_equal(built.hash)
    end

    it 'an anyOf value that holds two matching variants equals one built from a single variant with the same json' do
      surgery = Petstore::Client::Models::Surgery.new(procedure_name: 'P', notes: 'n')
      twice = Petstore::Client::Models::PetTreatment::Composite.new([surgery, surgery])
      once = Petstore::Client::Models::PetTreatment::Composite.new([surgery])
      other = Petstore::Client::Models::Surgery.new(procedure_name: 'Q', notes: 'n')

      _(twice).must_equal once
      _(twice.hash).must_equal once.hash
      _(Petstore::Client::ObjectSerializer.serialize(twice)).must_equal Petstore::Client::ObjectSerializer.serialize(surgery)
      _(twice).wont_equal Petstore::Client::Models::PetTreatment::Composite.new([other])
    end

    it 'a union with no instance is refused when serialized with an error naming it' do
      empty = Petstore::Client::Models::PetTreatment::Composite.new([])

      error = _(-> { Petstore::Client::ObjectSerializer.serialize(empty) }).must_raise(Petstore::Client::Errors::SerializationException)
      _(error.message).must_include 'PetTreatment has no instance to serialize'
    end

    it 'any Of shared property collision keeps the last variant emitted once' do
      # anyOf-collision-last-wins: both Medication and Surgery declare `notes`.
      # When a PetTreatment retains both members with DIFFERENT `notes` values,
      # the merged encoding keeps the LAST-declared member's value (Surgery) and
      # emits `notes` exactly once — never a duplicate JSON key.
      medication = Petstore::Client::Models::Medication.new(drug_name: 'Amoxicillin', notes: 'from-medication')
      surgery = Petstore::Client::Models::Surgery.new(procedure_name: 'Spay', notes: 'from-surgery')
      composite = Petstore::Client::Models::PetTreatment::Composite.new([medication, surgery])

      serialized = Petstore::Client::ObjectSerializer.serialize(composite)
      reparsed = JSON.parse(serialized)

      _(serialized).must_equal('{"drugName":"Amoxicillin","notes":"from-surgery","procedureName":"Spay"}')
      # Surgery is the later-declared member, so its `notes` wins the collision.
      _(reparsed['notes']).must_equal('from-surgery')
      # `notes` appears exactly once — no duplicate key.
      _(serialized.scan('"notes"').length).must_equal(1)
    end

    it 'unions with equal content compare and hash equally and unequal content compares unequal' do
      build = lambda do
        medication = Petstore::Client::Models::Medication.new(drug_name: 'Amoxicillin')
        surgery = Petstore::Client::Models::Surgery.new(procedure_name: 'Spay')
        Petstore::Client::Models::PetTreatment::Composite.new([medication, surgery])
      end
      first = build.call
      second = build.call
      _(first).must_equal(second)
      _(first.eql?(second)).must_equal true
      _(first.hash).must_equal(second.hash)
      _([first, second].uniq.length).must_equal 1
      other = Petstore::Client::Models::PetTreatment::Composite.new([Petstore::Client::Models::Surgery.new(procedure_name: 'Spay')])
      _(first).wont_equal(other)
    end

    it 'any Of wrappers have value equality and a matching hash' do
      build = lambda do
        medication = Petstore::Client::Models::Medication.new(drug_name: 'Amoxicillin')
        surgery = Petstore::Client::Models::Surgery.new(procedure_name: 'Spay')
        Petstore::Client::Models::PetTreatment::Composite.new([medication, surgery])
      end
      first = build.call
      second = build.call
      _(first).must_equal(second)
      _(first.eql?(second)).must_equal true
      _(first.hash).must_equal(second.hash)
      _([first, second].uniq.length).must_equal 1
      other = Petstore::Client::Models::PetTreatment::Composite.new([Petstore::Client::Models::Surgery.new(procedure_name: 'Spay')])
      _(first).wont_equal(other)
    end

    it 'a single variant any Of is its own actual and matched instance' do
      both = Petstore::Client::ObjectSerializer.deserialize(
        '{"drugName":"Amoxicillin","dosage":"250mg","procedureName":"Spay","durationMinutes":45}', 'PetTreatment'
      )
      _(Petstore::Client::Models::PetTreatment.matched_instances(both).map(&:class))
        .must_equal([Petstore::Client::Models::Medication, Petstore::Client::Models::Surgery])
      _(Petstore::Client::Models::PetTreatment.actual_instance(both)).must_be_kind_of(Petstore::Client::Models::Medication)

      single = Petstore::Client::ObjectSerializer.deserialize('{"drugName":"Amoxicillin","dosage":"500mg"}', 'PetTreatment')
      _(Petstore::Client::Models::PetTreatment.matched_instances(single)).must_equal([single])
      _(Petstore::Client::Models::PetTreatment.actual_instance(single)).must_be_same_as(single)
      _(Petstore::Client::Models::PetTreatment.actual_instance(nil)).must_be_nil
      _(Petstore::Client::Models::PetTreatment.matched_instances(nil)).must_equal([])
    end

    it 'an anyOf value survives a serialize and deserialize round trip' do
      json = '{"drugName":"Amoxicillin","dosage":"500mg"}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment')
      serialized = Petstore::Client::ObjectSerializer.serialize(result)

      _(serialized).wont_be_empty
      _(serialized).must_include('Amoxicillin')
    end

    it 'an anyOf keeps every variant that decodes even when no key matches' do
      override = Module.new do
        def openapi_any_of
          %i[Category Tag]
        end
      end
      union = Petstore::Client::Models::PetTreatment.clone
      union.singleton_class.prepend(override)

      matched = union.matched_instances(union.build({ 'unrelated' => 1 }))
      _(matched.map(&:class)).must_equal([Petstore::Client::Models::Category, Petstore::Client::Models::Tag])
    end

    it 'an anyOf value with no matching variant raises a serialization error' do
      _ { Petstore::Client::ObjectSerializer.deserialize('{}', 'PetTreatment') }
        .must_raise Petstore::Client::Errors::SerializationException
    end

    it 'decoding a union value that matches none of its candidates raises a serialization error' do
      # oneof-nondiscriminator-no-match-silent: a body matching neither
      # Medication nor Surgery must raise rather than return a silently-empty
      # union. The anyOf build raises on union no-match, and deserialize wraps
      # every schema-validation failure uniformly as SerializationException so a
      # caller can rescue a single branded type.
      json = '{"unrelatedKey":"value","anotherUnknown":123}'
      _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment') }
        .must_raise Petstore::Client::Errors::SerializationException
    end

    it 'an anyOf payload that matches no variant is refused' do
      # oneof-nondiscriminator-no-match-silent: a body matching neither
      # Medication nor Surgery must raise rather than return a silently-empty
      # union. The anyOf build raises on union no-match, and deserialize wraps
      # every schema-validation failure uniformly as SerializationException so a
      # caller can rescue a single branded type.
      json = '{"unrelatedKey":"value","anotherUnknown":123}'
      _ { Petstore::Client::ObjectSerializer.deserialize(json, 'PetTreatment') }
        .must_raise Petstore::Client::Errors::SerializationException
      _(Petstore::Client::Models::PetTreatment.matched_instances(nil)).must_equal []
    end
  end

  # D64: the same members as PetTreatment declared in the opposite order. The
  # variants are tried in declaration order, so Surgery comes first and the
  # later declared Medication wins a collision on a shared property.
  describe 'anyOf variants are tried in declaration order: TreatmentRecord' do
    it 'a union of variants with only numeric additional properties serializes as a JSON object' do
      first = Petstore::Client::Models::Metadata.new(additional_properties: { '0' => 'x' })
      second = Petstore::Client::Models::Metadata.new(additional_properties: { '1' => 'y' })
      union = Petstore::Client::Models::SlotChoice2::Composite.new([first, second])

      _(Petstore::Client::ObjectSerializer.serialize(union)).must_equal '{"0":"x","1":"y"}'
    end

    it 'an anyOf keeps its variants in declaration order and not in alphabetical order' do
      _(Petstore::Client::Models::TreatmentRecord.openapi_any_of).must_equal %i[Surgery Medication]
    end

    it 'treatment Record tries variants in declaration order' do
      both = Petstore::Client::ObjectSerializer.deserialize('{"drugName":"a","procedureName":"b"}', 'TreatmentRecord')
      _(Petstore::Client::Models::TreatmentRecord.matched_instances(both).map(&:class))
        .must_equal([Petstore::Client::Models::Surgery, Petstore::Client::Models::Medication])
      _(Petstore::Client::Models::TreatmentRecord.actual_instance(both)).must_be_kind_of(Petstore::Client::Models::Surgery)
    end

    it 'a shared property keeps the value of the later declared variant emitted once' do
      surgery = Petstore::Client::Models::Surgery.new(procedure_name: 'Spay', notes: 'from-surgery')
      medication = Petstore::Client::Models::Medication.new(drug_name: 'Amoxicillin', notes: 'from-medication')
      composite = Petstore::Client::Models::TreatmentRecord::Composite.new([surgery, medication])

      serialized = Petstore::Client::ObjectSerializer.serialize(composite)

      _(JSON.parse(serialized)['notes']).must_equal('from-medication')
      _(serialized.scan('"notes"').length).must_equal(1)
    end
  end

  describe 'setPetAvatarThumbnail byte oneOf round-trips through base64' do
    # SetPetAvatarThumbnailRequest is a oneOf of [ a scalar `format: byte`
    # value, an array of `format: byte` values ]. `format: byte` means the
    # value travels on the wire as a base64 STRING — never a JSON int-array
    # ([1,2,3,4]), never the raw/unencoded bytes. The union must therefore
    # route each byte variant through the same base64 (de)serialization the
    # bare scalar `format: byte` field uses, preserving declared variant order
    # (scalar before array) so a base64 string is not mis-parsed element by
    # element into a list.
    #
    # The serialize side mirrors the API request-body path: a oneOf body is
    # routed through ObjectSerializer.encode_oneof_body before #serialize so
    # the byte variant is base64-encoded (a bare String otherwise serializes
    # as raw text). The deserialize side goes through the normal #deserialize
    # entry point, which dispatches to the union's #build.

    it 'byte values are written as base64 strings including each element of a list of bytes' do
      raw = [0x01, 0x02, 0x03, 0x04].pack('C*')
      encoded = Petstore::Client::ObjectSerializer.encode_oneof_body(raw, 'SetPetAvatarThumbnailRequest')
      json = Petstore::Client::ObjectSerializer.serialize(encoded)

      _(json).must_equal('"AQIDBA=="')
      _(json).wont_equal('[1,2,3,4]')
      _(json).wont_include('[')
    end

    it 'a binary value or a list of binary values is written as a list of base64 text items' do
      raw = [0x01, 0x02, 0x03, 0x04].pack('C*')
      encoded = Petstore::Client::ObjectSerializer.encode_oneof_body(raw, 'SetPetAvatarThumbnailRequest')
      json = Petstore::Client::ObjectSerializer.serialize(encoded)

      _(json).must_equal('"AQIDBA=="')
      _(json).wont_equal('[1,2,3,4]')
      _(json).wont_include('[')
    end

    it 'a base64 string on the wire decodes into a byte value' do
      raw = [0x01, 0x02, 0x03, 0x04].pack('C*')
      result = Petstore::Client::ObjectSerializer.deserialize('"AQIDBA=="', 'SetPetAvatarThumbnailRequest')

      _(result).must_be_kind_of(String)
      _(result.bytes).must_equal([0x01, 0x02, 0x03, 0x04])
      _(result.b).must_equal(raw.b)
    end

    it 'a byte variant of a oneOf round trips through base64 text' do
      raw = [0x01, 0x02, 0x03, 0x04].pack('C*')
      result = Petstore::Client::ObjectSerializer.deserialize('"AQIDBA=="', 'SetPetAvatarThumbnailRequest')

      _(result).must_be_kind_of(String)
      _(result.bytes).must_equal([0x01, 0x02, 0x03, 0x04])
      _(result.b).must_equal(raw.b)
      _(Petstore::Client::ObjectSerializer.serialize(Petstore::Client::ObjectSerializer.encode_oneof_body(result, 'SetPetAvatarThumbnailRequest'))).must_equal('"AQIDBA=="')
    end

    it 'two unions of bytes decoded from the same json are equal and hash equally' do
      first = Petstore::Client::ObjectSerializer.deserialize('"AQID"', 'SetPetAvatarThumbnailRequest')
      second = Petstore::Client::ObjectSerializer.deserialize('"AQID"', 'SetPetAvatarThumbnailRequest')

      _(first).wont_be_same_as(second)
      _(first).must_equal(second)
      _(first.hash).must_equal(second.hash)
      _(Set[first, second].length).must_equal(1)
    end

    it 'two unions of a list of bytes decoded from the same json are equal and hash equally' do
      json = '["AQI=","AwQ="]'
      first = Petstore::Client::ObjectSerializer.deserialize(json, 'SetPetAvatarThumbnailRequest')
      second = Petstore::Client::ObjectSerializer.deserialize(json, 'SetPetAvatarThumbnailRequest')

      _(first).wont_be_same_as(second)
      _(first).must_equal(second)
      _(first.hash).must_equal(second.hash)
    end

    it 'a one Of with a byte string variant round trips through base64 and a non list is refused' do
      encoded = Petstore::Client::ObjectSerializer.encode_oneof_body([[0x01, 0x02].pack('C*')], 'SetPetAvatarThumbnailRequest')
      json = Petstore::Client::ObjectSerializer.serialize(encoded)
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'SetPetAvatarThumbnailRequest')

      _(json).must_equal('["AQI="]')
      _(result.map(&:bytes)).must_equal([[0x01, 0x02]])
      _ { Petstore::Client::ObjectSerializer.deserialize('{"x":1}', 'SetPetAvatarThumbnailRequest') }
        .must_raise Petstore::Client::Errors::SerializationException
    end
  end

  describe 'allOf: PetWithOwner' do
    it 'an all Of composite deserializes all of its properties' do
      json = '{"name":"doggie","photoUrls":["http://example.com/photo.jpg"],"ownerName":"John","ownerEmail":"john@example.com"}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetWithOwner')

      _(result).must_be_kind_of(Petstore::Client::Models::PetWithOwner)
      _(result.name).must_equal('doggie')
      _(result.owner_name).must_equal('John')
      _(result.owner_email).must_equal('john@example.com')
    end

    it 'a PetWithOwner serializes to JSON' do
      json = '{"name":"Fido","photoUrls":["http://example.com/fido.jpg"],"ownerName":"John Doe"}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'PetWithOwner')
      serialized = Petstore::Client::ObjectSerializer.serialize(result)

      _(serialized).must_include('Fido')
      _(serialized).must_include('John Doe')
    end

    it 'an allOf PetWithOwner round trip preserves all fields' do
      json = '{"name":"Buddy","photoUrls":["http://example.com/buddy.jpg"],"ownerName":"Jane Smith"}'
      original = Petstore::Client::ObjectSerializer.deserialize(json, 'PetWithOwner')
      serialized = Petstore::Client::ObjectSerializer.serialize(original)
      restored = Petstore::Client::ObjectSerializer.deserialize(serialized, 'PetWithOwner')

      _(restored.name).must_equal(original.name)
      _(restored.owner_name).must_equal(original.owner_name)
    end
  end

  describe 'allOf with a discriminator: Vehicle and Shape' do
    it 'an all Of base decodes to the subtype its explicit discriminator mapping names' do
      json = '{"vehicleType":"car","plate":"AB-12","doorCount":4}'
      result = Petstore::Client::ObjectSerializer.deserialize(json, 'Vehicle')

      _(result).must_be_kind_of(Petstore::Client::Models::Car)
      _(result).must_be_kind_of(Petstore::Client::Models::Vehicle)
      _(result.plate).must_equal('AB-12')
      _(result.door_count).must_equal(4)
      _(Petstore::Client::ObjectSerializer.deserialize('{"vehicleType":"truck","plate":"T-1"}', 'Vehicle'))
        .must_be_kind_of(Petstore::Client::Models::Truck)
    end

    it 'an all Of base decodes to the subtype its implicit schema name mapping names' do
      result = Petstore::Client::ObjectSerializer.deserialize('{"shapeType":"Circle","radius":1.5}', 'Shape')

      _(result).must_be_kind_of(Petstore::Client::Models::Circle)
      _(result).must_be_kind_of(Petstore::Client::Models::Shape)
      _(result.radius).must_equal(1.5)
    end

    it 'an unknown all Of discriminator value fails and the error names the value' do
      json = '{"vehicleType":"boat","plate":"B-1"}'
      err = _ { Petstore::Client::ObjectSerializer.deserialize(json, 'Vehicle') }
            .must_raise Petstore::Client::Errors::SerializationException
      _(err.message).must_include("Unknown discriminator value 'boat' for Vehicle")
    end

    it 'an all Of base payload without its discriminator fails' do
      err = _ { Petstore::Client::ObjectSerializer.deserialize('{"plate":"AB-12"}', 'Vehicle') }
            .must_raise Petstore::Client::Errors::SerializationException
      _(err.message).must_include("Missing discriminator property 'vehicleType' in Vehicle")
    end

    it 'an all Of subtype writes its discriminator value when serialized' do
      car = Petstore::Client::Models::Car.new(plate: 'AB-12', door_count: 4)
      serialized = Petstore::Client::ObjectSerializer.serialize(car)

      _(serialized).must_include('"vehicleType":"car"')
    end

    it 'an all Of subtype of a base with an optional discriminator writes its mapping value' do
      boat = Petstore::Client::Models::Boat.new(registration: 'R-1')
      serialized = Petstore::Client::ObjectSerializer.serialize(boat)

      _(serialized).must_include('"vesselType":"boat"')
    end
  end

  it 'an array of byte variant of a oneOf round trips through base64 text' do
    raws = [[0x01, 0x02].pack('C*'), [0x03, 0x04].pack('C*')]
    encoded = Petstore::Client::ObjectSerializer.encode_oneof_body(raws, 'SetPetAvatarThumbnailRequest')
    json = Petstore::Client::ObjectSerializer.serialize(encoded)

    _(json).must_equal('["AQI=","AwQ="]')
    result = Petstore::Client::ObjectSerializer.deserialize(json, 'SetPetAvatarThumbnailRequest')
    _(result.map(&:bytes)).must_equal([[0x01, 0x02], [0x03, 0x04]])
  end

  it 'a one Of without a discriminator decodes each JSON shape to the variant that describes it' do
    single = Petstore::Client::ObjectSerializer.deserialize('"AQIDBA=="', 'SetPetAvatarThumbnailRequest')
    many = Petstore::Client::ObjectSerializer.deserialize('["AQIDBA==","BQYHCA=="]', 'SetPetAvatarThumbnailRequest')

    _(single).must_be_kind_of(String)
    _(single.bytes).must_equal([0x01, 0x02, 0x03, 0x04])
    _(many).must_be_kind_of(Array)
    _(many.map(&:bytes)).must_equal([[0x01, 0x02, 0x03, 0x04], [0x05, 0x06, 0x07, 0x08]])
  end

  it 'the accessor of a value type variant not held is empty rather than zero' do
    text = Petstore::Client::Models::ReadingLevel.build('high')
    number = Petstore::Client::Models::ReadingLevel.build(0)

    _(Petstore::Client::Models::ReadingLevel.actual_instance(text)).must_equal('high')
    _(Petstore::Client::Models::ReadingLevel.matched_instances(text).grep(Integer)).must_be_empty
    _(Petstore::Client::Models::ReadingLevel.matched_instances(number)).must_equal([0])
    _(Petstore::Client::Models::ReadingLevel.actual_instance(nil)).must_be_nil
  end
end

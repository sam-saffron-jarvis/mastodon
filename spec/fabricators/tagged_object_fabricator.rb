# frozen_string_literal: true

class FabricatedTaggedObject < TaggedObject
  def save!
    status.save! if status.new_record?
    object.save! if object&.new_record?
    now = Time.now.utc.floor(6)
    row = Status.write do |db|
      StatusFixture::InsertTaggedObject.call(db, status_id: status.id, ap_type:, object_type:, uri:, object_id: object&.id || object_id, now:)
    end
    assign_attributes(row.to_h)
    self
  end
end

Fabricator(:tagged_object, from: FabricatedTaggedObject) do
  status
  object { Fabricate(:collection) }
  ap_type 'FeaturedCollection'
  uri     { Faker::Internet.device_token }
end

# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SiteUpload do
  describe 'stored image metadata' do
    it 'stores a PostgreSQL JSON object on insert and update' do
      upload = Fabricate(:site_upload)
      db = ApplicationRecord.lease_connection
      id = db.quote(upload.id)

      expect(db.select_value("SELECT json_typeof(meta) FROM site_uploads WHERE id = #{id}")).to eq('object')
      expect(upload.reload.meta).to include('width' => be_positive, 'height' => be_positive)

      upload.update!(meta: { width: 123, height: 456 })
      expect(db.select_value("SELECT meta->>'width' FROM site_uploads WHERE id = #{id}")).to eq('123')
      expect(upload.reload.meta).to eq('width' => 123, 'height' => 456)
    end

    it 'reads double-encoded image metadata without re-encoding it on the next save' do
      upload = Fabricate(:site_upload)
      db = ApplicationRecord.lease_connection
      id = db.quote(upload.id)
      meta = { 'width' => 111, 'height' => 222 }
      legacy = db.quote(meta.to_json.to_json)
      db.execute("UPDATE site_uploads SET meta = #{legacy}::json WHERE id = #{id}")

      expect(described_class.find(upload.id).meta).to eq(meta)
      upload.reload.update!(blurhash: 'new-hash')
      expect(db.select_value("SELECT json_typeof(meta) FROM site_uploads WHERE id = #{id}")).to eq('object')
      expect(upload.reload.meta).to eq(meta)
    end
  end

  describe '.for_slot' do
    it 'returns only the saved upload for that slot and does not initialize missing slots' do
      upload = Fabricate(:site_upload)

      expect(described_class.for_slot(upload.var)).to eq(upload)
      expect(described_class.for_slot('missing-slot')).to be_nil
    end
  end

  describe '#cache_key' do
    let(:site_upload) { described_class.new(var: 'var') }

    it 'returns cache_key' do
      expect(site_upload.cache_key).to eq 'site_uploads/var'
    end
  end
end

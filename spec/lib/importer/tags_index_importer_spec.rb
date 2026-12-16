# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Importer::TagsIndexImporter do
  it 'keeps nullable listability and the same ascending cursor for bulk and scope reads' do
    first = Fabricate(:tag, listable: nil)
    Fabricate(:tag, listable: false)
    last = Fabricate(:tag, listable: true)
    batches = []

    TagDiscovery.each_index_document_batch(limit: 1) { |batch| batches << batch.map(&:id) }

    expect(batches).to eq([[first.id], [last.id]])
    expect(TagDiscovery.index_documents.map(&:id)).to eq([first.id, last.id])
  end

  describe 'import!' do
    let(:pool) { Concurrent::FixedThreadPool.new(5) }
    let(:importer) { described_class.new(batch_size: 123, executor: pool) }

    before { Fabricate(:tag) }

    it 'indexes relevant tags' do
      expect { importer.import! }.to update_index(TagsIndex)
    end
  end
end

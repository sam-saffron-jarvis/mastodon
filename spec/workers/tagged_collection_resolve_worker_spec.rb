# frozen_string_literal: true

require 'rails_helper'

RSpec.describe TaggedCollectionResolveWorker do
  let(:status_id) { -42 }
  let(:uri) { 'https://example.com/collections/unknown' }

  describe '#perform' do
    subject { described_class.new.perform(status_id, uri, {}) }

    context 'with a non-existent status' do
      it 'returns nil' do
        expect(subject).to be_nil
      end
    end

    context 'with a discarded status' do
      let(:status_id) { Fabricate(:status).tap { |status| StatusFixture.write_row(status, deleted_at: 1.day.ago) }.id }

      it 'does not resolve the collection', :aggregate_failures do
        allow(ActivityPub::FetchRemoteFeaturedCollectionService).to receive(:new)

        expect(subject).to be_nil
        expect(ActivityPub::FetchRemoteFeaturedCollectionService).to_not have_received(:new)
      end
    end

    context 'with a status ID outside bigint range' do
      let(:status_id) { '9223372036854775808' }

      it 'returns nil' do
        expect(subject).to be_nil
      end
    end

    context 'with a decimal string status ID and an existing tag' do
      let(:status) { Fabricate(:status) }
      let(:status_id) { status.id.to_s }
      let(:collection) { Fabricate(:remote_collection, account: Fabricate(:remote_account), uri: uri) }

      it 'replaces a late URI-less resolution even when the inbox cached an empty list' do
        expect(status.tagged_objects).to be_empty
        collection
        subject
        expect(status.tagged_objects).to be_empty
        Posting::TaggedCollections.replace_from_federation(status, [collection])
        expect(status.reload.tagged_objects).to contain_exactly(have_attributes(object_id: collection.id, uri: uri))
      end

      it 'updates the matching tag without replacing it', :aggregate_failures do
        tag = Fabricate(:tagged_object, status: status, object: collection, ap_type: 'PreviousType', uri: 'https://example.com/legacy-tag')
        expect(StatusGraphQueries::FindStatus).not_to receive(:call)
        expect(StatusGraphQueries::TaggedObjectsForStatus).not_to receive(:call)

        subject

        row = TaggedObject.find(tag.id)
        expect(row).to have_attributes(id: tag.id, ap_type: 'FeaturedCollection', uri: 'https://example.com/legacy-tag')
      end
    end

    context 'with a valid user' do
      let(:status) { Fabricate(:status) }
      let(:status_id) { status.id }

      let(:service_double) { instance_double(ActivityPub::FetchRemoteFeaturedCollectionService) }

      before do
        allow(ActivityPub::FetchRemoteFeaturedCollectionService).to receive(:new).and_return(service_double)

        allow(service_double)
          .to receive(:call)
          .with(uri, anything) do
            Fabricate(:remote_collection, account: Fabricate.build(:account, domain: 'example.com'), uri: uri)
          end
      end

      it 'does not attach when the status is discarded during resolution', :aggregate_failures do
        allow(service_double).to receive(:call).with(uri, anything) do
          status.discard!
          Fabricate(:remote_collection, account: Fabricate(:remote_account), uri: uri)
        end

        expect { subject }.not_to change { status.reload.tagged_objects.count }
        expect(status.reload).to be_discarded
      end

      it 'resolves the collection and adds a new tagged object', :aggregate_failures do
        expect { subject }
          .to change { status.reload.tagged_objects }
          .from([])
          .to(a_collection_including(having_attributes(object: having_attributes(uri: uri))))

        expect(service_double).to have_received(:call).once
      end
    end
  end
end

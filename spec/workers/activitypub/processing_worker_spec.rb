# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPub::ProcessingWorker do
  subject { described_class.new }

  let(:account) { Fabricate(:account) }

  describe '#perform' do
    it 'does not retry a duplicate featured hashtag from an accepted remote actor' do
      actor = Fabricate(:remote_account, featured_collection_url: 'https://example.com/featured')
      create_featured_tag(account: actor, name: 'MixedCase')
      body = {
        '@context' => 'https://www.w3.org/ns/activitystreams',
        'id' => "#{actor.uri}/adds/1",
        'type' => 'Add', 'actor' => actor.uri, 'target' => actor.featured_collection_url,
        'object' => { 'type' => 'Hashtag', 'name' => '#MixedCase', 'href' => 'https://example.com/tags/mixedcase' },
      }.to_json

      expect { subject.perform(actor.id, body) }.to_not change { actor.featured_tags.map(&:id) }
    end

    it 'delegates to ActivityPub::ProcessActivityService' do
      allow(ActivityPub::ProcessActivityService).to receive(:new)
        .and_return(instance_double(ActivityPub::ProcessActivityService, call: nil))
      subject.perform(account.id, '')
      expect(ActivityPub::ProcessActivityService).to have_received(:new)
    end
  end
end

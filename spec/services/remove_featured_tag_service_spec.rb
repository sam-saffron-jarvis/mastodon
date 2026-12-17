# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoveFeaturedTagService do
  describe '#call' do
    context 'with a featured tag' do
      let(:featured_tag) { create_featured_tag }

      context 'when called by a local account' do
        let(:account) { Fabricate(:account, domain: nil) }

        it 'destroys the featured tag and sends a distribution' do
          subject.call(account, featured_tag)

          expect(FeaturedTags.find(featured_tag.id)).to be_nil
          expect(ActivityPub::AccountRawDistributionWorker)
            .to have_enqueued_sidekiq_job(anything, account.id)
        end
      end

      context 'when called by a non local account' do
        let(:account) { Fabricate(:account, domain: 'host.example') }

        it 'raises argument error' do
          expect { subject.call(account, featured_tag) }
            .to raise_error(ArgumentError)
        end
      end
    end
  end
end

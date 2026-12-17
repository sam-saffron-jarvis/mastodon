# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PurgeCustomEmojiWorker do
  let(:worker) { described_class.new }

  let(:domain) { 'evil' }

  before do
    Fabricate(:custom_emoji)
    Fabricate(:custom_emoji, domain: 'example.com')
    Fabricate.times(5, :custom_emoji, domain: domain)
  end

  it 'resumes at the first ID after the cursor, including only dot-boundary subdomains' do
    cursor = Fabricate(:custom_emoji, domain: domain)
    first = Fabricate(:custom_emoji, domain: "child.#{domain}")
    Fabricate(:custom_emoji, domain: "not#{domain}")
    second = Fabricate(:custom_emoji, domain: domain)
    stub_const('PurgeCustomEmojiWorker::BATCH_SIZE', 1)

    expect(worker.build_enumerator(domain, cursor: cursor.id).to_a).to eq([[[first], first.id], [[second], second.id]])
    expect(EmojiPurgeTargets.for_domain(domain).each.to_a).to include(second).and not_include(first)
  end

  describe '#perform' do
    context 'when domain is nil' do
      it 'does not delete emojis' do
        expect { worker.perform(nil) }
          .to_not(change(CustomEmoji, :count))
      end
    end

    context 'when passing a domain' do
      it 'deletes emojis from this domain only' do
        expect { worker.perform(domain) }
          .to change { EmojiPurgeTargets.for_domain(domain).count }.to(0)
          .and not_change { CustomEmoji.each_for_export.count }
          .and(not_change { EmojiPurgeTargets.for_domain('example.com').count })
      end
    end
  end
end

# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PreviewCard do
  describe '.linked_urls_for_status' do
    it 'does not hide additional cards or include links from another status' do
      status = Fabricate(:status)
      first = Fabricate(:preview_card)
      second = Fabricate(:preview_card)
      unrelated = Fabricate(:preview_card)
      PreviewCardsStatus.attach!(status: status, preview_card: first)
      PreviewCardsStatus.attach!(status: status, preview_card: second)
      PreviewCardsStatus.attach!(status: Fabricate(:status), preview_card: unrelated)

      expect(described_class.linked_urls_for_status(status.id)).to contain_exactly(first.url, second.url)
    end
  end

  describe 'Validations' do
    describe 'url' do
      it { is_expected.to allow_values('http://example.host/path', 'https://example.host/path').for(:url) }
      it { is_expected.to_not allow_value('javascript:alert()').for(:url) }
    end
  end
end

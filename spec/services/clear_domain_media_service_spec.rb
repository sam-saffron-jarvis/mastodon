# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ClearDomainMediaService do
  subject { described_class.new }

  let!(:bad_account) { Fabricate(:account, username: 'badguy666', domain: 'evil.org') }
  let!(:bad_status_plain) { Fabricate(:status, account: bad_account, text: 'You suck') }
  let!(:bad_status_with_attachment) { Fabricate(:status, account: bad_account, text: 'Hahaha') }
  let!(:bad_attachment) { Fabricate(:media_attachment, account: bad_account, status: bad_status_with_attachment, file: attachment_fixture('attachment.jpg')) }

  it 'deletes blocked emoji including subdomains without removing lookalikes' do
    blocked = Fabricate(:custom_emoji, domain: 'images.evil.org')
    unrelated = Fabricate(:custom_emoji, domain: 'notevil.org')
    subject.call(DomainBlock.create!(domain: 'evil.org', severity: :silence, reject_media: true))

    expect(CustomEmoji.find_by(id: blocked.id)).to be_nil
    expect(unrelated.reload).to be_persisted
  end

  describe 'for a silence with reject media' do
    before do
      subject.call(DomainBlock.create!(domain: 'evil.org', severity: :silence, reject_media: true))
    end

    it 'leaves the domains status and attachments, but clears media' do
      expect { bad_status_plain.reload }.to_not raise_error
      expect { bad_status_with_attachment.reload }.to_not raise_error
      expect { bad_attachment.reload }.to_not raise_error
      expect(bad_attachment.file.exists?).to be false
    end
  end
end

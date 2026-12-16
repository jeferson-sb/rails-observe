# Run with `bin/rails runner /lab/ids.rb` inside the lab container: lists records traffic.rb can request.
File.write("/lab/ids.json", JSON.generate(
  stories: Story.where(is_deleted: false).limit(80).pluck(:short_id),
  users: User.limit(40).pluck(:username),
  tags: Tag.pluck(:tag).first(30)
))

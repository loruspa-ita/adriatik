insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('profile-photos', 'profile-photos', false, 262144, array['image/jpeg']);

create policy "Members can see profile photos"
on storage.objects for select to authenticated
using (bucket_id = 'profile-photos');

create policy "Members can add their profile photo"
on storage.objects for insert to authenticated
with check (bucket_id = 'profile-photos' and name = (select auth.uid())::text || '.jpg');

create policy "Members can change their profile photo"
on storage.objects for update to authenticated
using (bucket_id = 'profile-photos' and name = (select auth.uid())::text || '.jpg')
with check (bucket_id = 'profile-photos' and name = (select auth.uid())::text || '.jpg');

create policy "Members can remove their profile photo"
on storage.objects for delete to authenticated
using (bucket_id = 'profile-photos' and name = (select auth.uid())::text || '.jpg');

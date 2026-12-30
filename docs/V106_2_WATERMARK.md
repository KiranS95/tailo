# V106.2 learner viewer watermark
Apply migration 009 after 008, as the migration owner. Only the authenticated learner session response receives its own stable opaque platform user ID. Anonymous responses and catalogue/preview endpoints remain unchanged. The ID is not a credential. The viewer ID is displayed on all enrolled full videos, including free enrolled courses, not public or unpaid preview clips. The application-controlled player supports inline playback, seeking, mute and full screen (or a viewport-wide fallback), including a moving viewer ID overlay. Native full-screen and picture-in-picture controls are not exposed for full videos. Reduced-motion viewers get a static watermark. Standard course access controls and media storage remain unchanged.
Upload only the files in the patch, preserving the current wrangler.jsonc and existing TRAINING_MEDIA R2 binding. No new secrets, charges, or services are introduced.
Test: sign in, open a paid eligible course, compare viewer ID in normal and fullscreen playback, pause and resume, check completion, check another learner shows a different ID, verify guest/unpaid preview has no personalized ID. Verify video with sound where available. On devices without supported element fullscreen, Tailo uses its own expanded view. A client-side overlay helps deter leaks and trace screen recordings but can be cropped, removed, bypassed through developer tools or raw media capture. It is not DRM or evidence by itself. Do not label the viewer a leaker without investigation. Browser UAT remains pending; migration and typecheck/build locally verified.
For Super Admin to look up a viewer ID from a recording, execute in Neon using the authorized migration owner:
```sql
SELECT p.id AS user_id, p.display_name, i.email
FROM tailo.platform_users p
JOIN tailo.learner_google_identity i ON i.user_id=p.id
WHERE p.id = 'REPLACE_WITH_VIEWER_UUID'::uuid;
```
This lookup is not exposed publicly. Dedicated Super Admin lookup UI remains follow-on. Viewer ID display avoids exposing email/phone in the footage.

## V106.2.1 follow-up
Per Kiran’s request, the moving watermark now displays the authenticated account login email instead of the opaque UUID. The private session already returns this email, so no migration is required; migration 009 stays in place. The public and unpaid preview remain unpersonalized. Email can become visible to others if a screen or recording is shared; disclose this in student onboarding/privacy notice. The watermark is not proof of an individual’s responsibility.

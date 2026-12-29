import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {PGlite} from '@electric-sql/pglite';
test('foundation migration, tenant-linked foreign keys, RLS, public role',async()=>{
  const db=new PGlite();
  try{
    await db.exec(await readFile(new URL('../db/migrations/001_foundation.sql',import.meta.url),'utf8'));
    const about=await db.query("select language, company_name from tailo.public_about order by language");
    assert.deepEqual(about.rows,[{language:'en',company_name:'KiMis Digital'},{language:'kn',company_name:'KiMis Digital'}]);
    const u=(await db.query("insert into tailo.platform_users(display_name) values ('Test fixture') returning id")).rows[0].id;
    const a=(await db.query("insert into tailo.boutiques(slug,name) values ('boutique-a','Boutique A') returning id")).rows[0].id;
    const b=(await db.query("insert into tailo.boutiques(slug,name) values ('boutique-b','Boutique B') returning id")).rows[0].id;
    const branch=(await db.query("insert into tailo.branches(boutique_id,code,name,is_default) values ($1,'MAIN','Main',true) returning id",[a])).rows[0].id;
    await db.query("insert into tailo.boutique_memberships(boutique_id,user_id,membership_type) values ($1,$2,'staff')",[b,u]);
    await assert.rejects(db.query("insert into tailo.membership_branches(boutique_id,user_id,branch_id) values ($1,$2,$3)",[b,u,branch]),/foreign key/);
    await assert.rejects(db.query("insert into tailo.branches(boutique_id,code,name,is_default) values ($1,'OTHER','Other',true)",[a]),/duplicate key/);
    const role=(await db.query("insert into tailo.boutique_roles(boutique_id,code,name) values ($1,'tailor','Tailor') returning id",[a])).rows[0].id;
    await assert.rejects(db.query("insert into tailo.membership_roles(boutique_id,user_id,role_id) values ($1,$2,$3)",[b,u,role]),/foreign key/);
    for(const table of ['boutique_customers','boutique_students']){
      for(const tenant of [a,b])await db.query(`insert into tailo.${table}(boutique_id,user_id) values ($1,$2)`,[tenant,u]);
    }
    await db.exec("create role tailo_public_runtime login noinherit; grant usage on schema tailo to tailo_public_runtime; grant select on tailo.public_about to tailo_public_runtime; set role tailo_public_runtime;");
    assert.equal((await db.query("select * from tailo.public_about")).rows.length,2);
    await assert.rejects(db.query("select * from tailo.platform_users"),/permission denied/);
    await assert.rejects(db.query("select * from tailo.boutiques"),/permission denied/);
    await assert.rejects(db.query("insert into tailo.about_versions(company_name,tagline) values ('X','Y')"),/permission denied/);
    await db.exec("reset role; grant select on tailo.platform_users to tailo_public_runtime; set role tailo_public_runtime;");
    assert.equal((await db.query("select * from tailo.platform_users")).rows.length,0);
    await db.exec("reset role; revoke select on tailo.platform_users from tailo_public_runtime;");
  }finally{await db.close()}
});
